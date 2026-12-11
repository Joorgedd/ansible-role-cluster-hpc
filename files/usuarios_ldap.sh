#!/bin/bash
# usuarios_ldap.sh - Gestion de usuarios, grupos y cuotas (atributo quotaMB) en LDAP
[ -r /etc/cluster_hpc.conf ] && . /etc/cluster_hpc.conf
BASE="${LDAP_BASE:-dc=ldap,dc=jdominguez,dc=local}"
OU_U="ou=usuarios,$BASE"
OU_G="ou=grupos,$BASE"
ADMIN="cn=admin,$BASE"
SECRET="/root/.ldap.secret"          # contrasena del admin (sin salto de linea)
URI="ldap://localhost"
HOMES="/home"
SKEL="/etc/skel"
UID_MIN=10001
GID_MIN=5001
GRUPO_DEF="general"
CUOTA_DEF=10
CUOTA_MAX=102400
GRUPO_HUERFANOS="sin_grupo"

ayuda() {
cat <<EOF
Uso: $0 <opcion> [parametros]

  -help                                Muestra esta ayuda.
  -addgroup <grupo>                    Crea el grupo LDAP si no existe.
  -delgroup <grupo>                    Borra el grupo. Sus usuarios pasan al grupo
                                       '$GRUPO_HUERFANOS' (se crea si hace falta).
  -lsgroup                             Lista los grupos (gid y numero de usuarios).
  -adduser <usuario> [grupo] [quota]   Crea el usuario (grupo por defecto '$GRUPO_DEF',
                                       cuota por defecto $CUOTA_DEF MB). Si el grupo no
                                       existe lo crea. Si el usuario ya existe comprueba
                                       y corrige su grupo y su cuota. Crea el home desde
                                       $SKEL con permisos 700.
  -deluser <usuario>                   Borra el usuario, su home, su correo y su cuota.
  -lista                               Grupos y los usuarios de cada uno.
  -lsuser                              Usuarios con su grupo y su cuota (quotaMB).
  -addfileuser <archivo>               Crea/actualiza usuarios de un archivo con
                                       columnas: usuario grupo quota
  -delfileuser <archivo>               Borra los usuarios de la 1a columna del archivo.

La cuota (MB, entero 1..$CUOTA_MAX) se guarda en el atributo LDAP 'quotaMB'
(clase auxiliar 'cuotaUsuario').
EOF
}

error()  { echo "ERROR: $*" >&2; exit 1; }
aviso()  { echo "ERROR: $*" >&2; return 1; }

# ---------------- utilidades LDAP ----------------
[ "$(id -u)" -ne 0 ] && [ "$1" != "-help" ] && [ -n "$1" ] && error "Este script debe ejecutarse como root."

lsearch() { ldapsearch -x -LLL -o ldif-wrap=no -H "$URI" "$@" 2>/dev/null; }
lmodify() { ldapmodify -x -H "$URI" -D "$ADMIN" -y "$SECRET" >/dev/null; }
ladd()    { ldapadd    -x -H "$URI" -D "$ADMIN" -y "$SECRET" >/dev/null; }
ldel()    { ldapdelete -x -H "$URI" -D "$ADMIN" -y "$SECRET" "$1" >/dev/null; }

comprobar_ldap() {
    [ -r "$SECRET" ] || error "No existe el archivo de contrasena $SECRET."
    lsearch -b "$BASE" -s base dn >/dev/null || error "No se puede conectar con el servidor LDAP ($URI)."
}

nombre_valido() { [[ "$1" =~ ^[A-Za-z_][A-Za-z0-9_.-]{0,31}$ ]]; }
cuota_valida()  { [[ "$1" =~ ^[0-9]+$ ]] && [ "$((10#$1))" -ge 1 ] && [ "$((10#$1))" -le $CUOTA_MAX ]; }

grupo_existe()   { [ -n "$(lsearch -b "$OU_G" "(&(objectClass=posixGroup)(cn=$1))" dn)" ]; }
usuario_existe() { [ -n "$(lsearch -b "$OU_U" "(&(objectClass=posixAccount)(uid=$1))" dn)" ]; }
gid_de_grupo()   { lsearch -b "$OU_G" "(&(objectClass=posixGroup)(cn=$1))" gidNumber | awk '/^gidNumber:/{print $2}'; }
grupo_de_gid()   { lsearch -b "$OU_G" "(&(objectClass=posixGroup)(gidNumber=$1))" cn | awk '/^cn:/{print $2}'; }
attr_usuario()   { lsearch -b "$OU_U" "(uid=$1)" "$2" | awk -v a="$2:" '$1==a{print $2}'; }
tiene_clase()    { lsearch -b "$OU_U" "(&(uid=$1)(objectClass=$2))" dn | grep -q .; }

siguiente_num() {   # $1 = atributo, $2 = minimo
    local max
    max=$(lsearch -b "$BASE" "($1=*)" "$1" | awk -v a="$1:" '$1==a{print $2}' | sort -n | tail -1)
    if [ -z "$max" ] || [ "$max" -lt "$2" ]; then echo "$2"; else echo $((max+1)); fi
}

quitar_de_grupos() {  # quita memberUid=$1 de todos los grupos
    local dn
    lsearch -b "$OU_G" "(memberUid=$1)" dn | awk '/^dn:/{print substr($0,5)}' | while read -r dn; do
        printf 'dn: %s\nchangetype: modify\ndelete: memberUid\nmemberUid: %s\n' "$dn" "$1" | lmodify
    done
}

anadir_a_grupo() {    # $1 usuario $2 grupo
    lsearch -b "$OU_G" "(&(cn=$2)(memberUid=$1))" dn | grep -q . && return 0
    printf 'dn: cn=%s,%s\nchangetype: modify\nadd: memberUid\nmemberUid: %s\n' "$2" "$OU_G" "$1" | lmodify
}

# ---------------- grupos ----------------
addgroup() {
    local g=$1 gid
    [ -z "$g" ] && { aviso "Falta el nombre del grupo."; return 1; }
    nombre_valido "$g" || { aviso "Nombre de grupo no valido: '$g'."; return 1; }
    if grupo_existe "$g"; then echo "El grupo '$g' ya existe, no se crea."; return 0; fi
    gid=$(siguiente_num gidNumber $GID_MIN)
    printf 'dn: cn=%s,%s\nobjectClass: top\nobjectClass: posixGroup\ncn: %s\ngidNumber: %s\n' \
        "$g" "$OU_G" "$g" "$gid" | ladd || { aviso "No se pudo crear el grupo '$g'."; return 1; }
    echo "Grupo '$g' creado correctamente (gidNumber $gid)."
}

delgroup() {
    local g=$1 gid usuarios u nuevo_gid
    [ -z "$g" ] && { aviso "Falta el nombre del grupo."; return 1; }
    grupo_existe "$g" || { echo "El grupo '$g' no existe."; return 1; }
    gid=$(gid_de_grupo "$g")
    usuarios=$(lsearch -b "$OU_U" "(&(objectClass=posixAccount)(gidNumber=$gid))" uid | awk '/^uid:/{print $2}')
    if [ -n "$usuarios" ]; then
        [ "$g" = "$GRUPO_HUERFANOS" ] && { aviso "El grupo '$g' tiene usuarios como grupo principal; muevelos antes."; return 1; }
        addgroup "$GRUPO_HUERFANOS" >/dev/null
        nuevo_gid=$(gid_de_grupo "$GRUPO_HUERFANOS")
        for u in $usuarios; do
            printf 'dn: uid=%s,%s\nchangetype: modify\nreplace: gidNumber\ngidNumber: %s\n' "$u" "$OU_U" "$nuevo_gid" | lmodify
            anadir_a_grupo "$u" "$GRUPO_HUERFANOS"
            [ -d "$HOMES/$u" ] && chgrp -R "$nuevo_gid" "$HOMES/$u"
            echo "  Usuario '$u' movido del grupo '$g' al grupo '$GRUPO_HUERFANOS'."
        done
    fi
    ldel "cn=$g,$OU_G" || { aviso "No se pudo borrar el grupo '$g'."; return 1; }
    echo "Grupo '$g' eliminado correctamente."
}

lsgroup() {
    local n=0 cn gid num
    echo "GRUPO                GID      USUARIOS"
    echo "--------------------------------------"
    while read -r cn gid; do
        num=$(lsearch -b "$OU_U" "(&(objectClass=posixAccount)(gidNumber=$gid))" uid | grep -c '^uid:')
        printf "%-20s %-8s %s\n" "$cn" "$gid" "$num"
        n=$((n+1))
    done < <(lsearch -b "$OU_G" "(objectClass=posixGroup)" cn gidNumber |
             awk '/^cn:/{c=$2} /^gidNumber:/{g=$2} /^$/{if(c!="")print c, g; c=""} END{if(c!="")print c, g}' | sort)
    [ $n -eq 0 ] && echo "(no hay grupos)"
}

# ---------------- usuarios ----------------
crear_home() {   # $1 usuario $2 uid $3 gid
    local h="$HOMES/$1"
    if [ ! -d "$h" ]; then
        mkdir -p "$h" && cp -a "$SKEL/." "$h/" 2>/dev/null
        chown -R "$2:$3" "$h"; chmod 700 "$h"
        echo "  Home $h creado desde $SKEL (propietario $1, permisos 700)."
    fi
}

adduser() {
    local u=$1 g=${2:-$GRUPO_DEF} q=${3:-$CUOTA_DEF} gid uidn act_gid act_q act_g cambios=0
    [ -z "$u" ] && { aviso "Falta el nombre del usuario."; return 1; }
    nombre_valido "$u" || { aviso "Nombre de usuario no valido: '$u'."; return 1; }
    nombre_valido "$g" || { aviso "Nombre de grupo no valido: '$g'."; return 1; }
    cuota_valida "$q"  || { aviso "Cuota no valida para '$u': '$q' (entero entre 1 y $CUOTA_MAX MB)."; return 1; }
    q=$((10#$q))

    if ! grupo_existe "$g"; then
        echo "  El grupo '$g' no existe: se crea."
        addgroup "$g" | sed 's/^/  /'
    fi
    gid=$(gid_de_grupo "$g")

    if ! usuario_existe "$u"; then
        uidn=$(siguiente_num uidNumber $UID_MIN)
        ladd <<EOF || { aviso "No se pudo crear el usuario '$u'."; return 1; }
dn: uid=$u,$OU_U
objectClass: top
objectClass: inetOrgPerson
objectClass: posixAccount
objectClass: shadowAccount
objectClass: cuotaUsuario
uid: $u
cn: $u
sn: $u
uidNumber: $uidn
gidNumber: $gid
homeDirectory: $HOMES/$u
loginShell: /bin/bash
shadowLastChange: $(( $(date +%s) / 86400 ))
userPassword: $(slappasswd -s "$u")
quotaMB: $q
EOF
        anadir_a_grupo "$u" "$g"
        echo "Usuario '$u' creado (uid $uidn, grupo $g, cuota $q MB)."
        crear_home "$u" "$uidn" "$gid"
        return 0
    fi

    # El usuario ya existe: comprobar grupo y cuota
    uidn=$(attr_usuario "$u" uidNumber)
    act_gid=$(attr_usuario "$u" gidNumber)
    act_q=$(attr_usuario "$u" quotaMB)
    if [ "$act_gid" != "$gid" ]; then
        act_g=$(grupo_de_gid "$act_gid")
        printf 'dn: uid=%s,%s\nchangetype: modify\nreplace: gidNumber\ngidNumber: %s\n' "$u" "$OU_U" "$gid" | lmodify
        quitar_de_grupos "$u"
        [ -d "$HOMES/$u" ] && chgrp -R "$gid" "$HOMES/$u"
        echo "Usuario '$u' ya existe: grupo cambiado de '${act_g:-?}' a '$g'."
        cambios=1
    fi
    anadir_a_grupo "$u" "$g"
    if [ "$act_q" != "$q" ]; then
        if tiene_clase "$u" cuotaUsuario; then
            printf 'dn: uid=%s,%s\nchangetype: modify\nreplace: quotaMB\nquotaMB: %s\n' "$u" "$OU_U" "$q" | lmodify
        else
            printf 'dn: uid=%s,%s\nchangetype: modify\nadd: objectClass\nobjectClass: cuotaUsuario\n-\nadd: quotaMB\nquotaMB: %s\n' "$u" "$OU_U" "$q" | lmodify
        fi
        echo "Usuario '$u' ya existe: cuota cambiada de ${act_q:-ninguna} a $q MB."
        cambios=1
    fi
    [ $cambios -eq 0 ] && echo "Usuario '$u' ya existe con grupo '$g' y cuota $q MB: no se crea ni se modifica."
    crear_home "$u" "$uidn" "$gid"
    return 0
}

deluser() {
    local u=$1 uidn
    [ -z "$u" ] && { aviso "Falta el nombre del usuario."; return 1; }
    usuario_existe "$u" || { echo "El usuario '$u' no existe."; return 1; }
    uidn=$(attr_usuario "$u" uidNumber)
    pkill -KILL -u "$uidn" 2>/dev/null
    command -v setquota >/dev/null && setquota -u "$uidn" 0 0 0 0 "$HOMES" 2>/dev/null
    quitar_de_grupos "$u"
    ldel "uid=$u,$OU_U" || { aviso "No se pudo borrar el usuario '$u'."; return 1; }
    rm -rf "${HOMES:?}/$u" "/var/mail/$u" "/var/spool/cron/crontabs/$u"
    echo "Usuario '$u' eliminado correctamente (entrada LDAP, home y datos asociados)."
}

# mapa gid -> nombre de grupo
mapa_grupos() {
    lsearch -b "$OU_G" "(objectClass=posixGroup)" cn gidNumber |
        awk '/^cn:/{c=$2} /^gidNumber:/{g=$2} /^$/{if(c!="")print g, c; c=""} END{if(c!="")print g, c}'
}
datos_usuarios() {   # uid gidNumber quotaMB
    lsearch -b "$OU_U" "(objectClass=posixAccount)" uid gidNumber quotaMB |
        awk '/^uid:/{u=$2} /^gidNumber:/{g=$2} /^quotaMB:/{q=$2}
             /^$/{if(u!="")print u, g, (q==""?"-":q); u="";g="";q=""}
             END{if(u!="")print u, g, (q==""?"-":q)}'
}

lsuser() {
    declare -A GN
    local g c u q n=0
    while read -r g c; do GN[$g]=$c; done < <(mapa_grupos)
    while read -r u g q; do
        printf "Usuario: %-16s Grupo: %-12s Quota: %-3s MB\n" "$u" "${GN[$g]:-$g}" "$q"
        n=$((n+1))
    done < <(datos_usuarios | sort)
    [ $n -eq 0 ] && echo "(no hay usuarios)"
}

lista() {
    local g c u ug q primero=1 hay
    mapfile -t USUARIOS < <(datos_usuarios | sort)
    while read -r g c; do
        [ $primero -eq 0 ] && echo
        primero=0
        echo "Grupo: $c"
        hay=0
        for linea in "${USUARIOS[@]}"; do
            read -r u ug q <<< "$linea"
            [ "$ug" = "$g" ] && { echo "- $u"; hay=1; }
        done
        [ $hay -eq 0 ] && echo "  (sin usuarios)"
    done < <(mapa_grupos | sort -k2)
    [ $primero -eq 1 ] && echo "(no hay grupos)"
}

comprobar_archivo() {
    [ -z "$1" ] && error "Falta el nombre del archivo."
    [ -f "$1" ] || error "El archivo '$1' no existe."
    [ -r "$1" ] || error "No se puede leer el archivo '$1'."
}

addfileuser() {
    local f=$1 u g q resto n=0
    comprobar_archivo "$f"
    while read -r u g q resto || [ -n "$u" ]; do
        n=$((n+1))
        [ -z "$u" ] && continue
        [[ "$u" == \#* ]] && continue
        if [ -z "$g" ] || [ -z "$q" ]; then
            echo "ERROR linea $n: se esperan 3 columnas (usuario grupo quota)." >&2; continue
        fi
        adduser "$u" "$g" "$q"
    done < "$f"
}

delfileuser() {
    local f=$1 u resto
    comprobar_archivo "$f"
    while read -r u resto || [ -n "$u" ]; do
        [ -z "$u" ] && continue
        [[ "$u" == \#* ]] && continue
        deluser "$u"
    done < "$f"
}

# ---------------- principal ----------------
[ $# -eq 0 ] && { echo "ERROR: no se ha indicado ninguna opcion." >&2; echo "Use '$0 -help' para ver la ayuda." >&2; exit 1; }

case "$1" in
    -help|--help|-h) ayuda; exit 0 ;;
    -addgroup|-delgroup|-lsgroup|-adduser|-deluser|-lista|-lsuser|-addfileuser|-delfileuser) ;;
    *) echo "ERROR: opcion desconocida '$1'." >&2; echo "Use '$0 -help' para ver la ayuda." >&2; exit 1 ;;
esac

comprobar_ldap
op=$1; shift
case "$op" in
    -addgroup)    [ $# -ne 1 ] && error "Uso: $0 -addgroup <grupo>";   addgroup "$1" ;;
    -delgroup)    [ $# -ne 1 ] && error "Uso: $0 -delgroup <grupo>";   delgroup "$1" ;;
    -lsgroup)     lsgroup ;;
    -adduser)     [ $# -lt 1 ] || [ $# -gt 3 ] && error "Uso: $0 -adduser <usuario> [grupo] [quota]"
                  adduser "$@" ;;
    -deluser)     [ $# -ne 1 ] && error "Uso: $0 -deluser <usuario>"; deluser "$1" ;;
    -lista)       lista ;;
    -lsuser)      lsuser ;;
    -addfileuser) [ $# -ne 1 ] && error "Uso: $0 -addfileuser <archivo>"; addfileuser "$1" ;;
    -delfileuser) [ $# -ne 1 ] && error "Uso: $0 -delfileuser <archivo>"; delfileuser "$1" ;;
esac
exit 0
