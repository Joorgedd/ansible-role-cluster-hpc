#!/bin/bash
# generar_usuarios.sh - Genera usuarios aleatorios con formato "nombre_XX GRUPO CUOTA"
[ -r /etc/cluster_hpc.conf ] && . /etc/cluster_hpc.conf
NOMBRE="${CLUSTER_NOMBRE:-jdominguez}"
GRUPOS=(A B C)
MAX=99
ARCHIVO_DEF="usuarios.dat"

ayuda() {
cat <<EOF
Uso:
  $0 -help
  $0 -crear <N> [-archivo <nombre_archivo>]

Genera usuarios aleatorios y los guarda en un archivo (por defecto: $ARCHIVO_DEF).
Cada linea tiene el formato:   ${NOMBRE}_XX GRUPO CUOTA
  - XX     : numero entre 01 y 99 (siempre dos digitos, sin repetir)
  - GRUPO  : A, B o C (aleatorio)
  - CUOTA  : entero aleatorio entre 1 y 10 (MB)

Opciones:
  -help                 Muestra esta ayuda.
  -crear <N>            Deja el archivo con exactamente N usuarios (1..$MAX).
                        Si el archivo no existe lo crea. Si ya tiene N o mas
                        usuarios no lo modifica. Si tiene menos, crea solo los
                        que faltan, sin repetir nombres existentes.
  -archivo <fichero>    Archivo donde se guardan los usuarios.
EOF
}

error() { echo "ERROR: $*" >&2; echo "Use '$0 -help' para ver la ayuda." >&2; exit 1; }

[ $# -eq 0 ] && error "No se han indicado argumentos."

N=""; ARCHIVO=""
while [ $# -gt 0 ]; do
    case "$1" in
        -help|--help|-h) ayuda; exit 0 ;;
        -crear)
            [ -z "$2" ] && error "La opcion -crear necesita un numero N."
            N="$2"; shift 2 ;;
        -archivo)
            [ -z "$2" ] && error "La opcion -archivo necesita un nombre de archivo."
            ARCHIVO="$2"; shift 2 ;;
        *) error "Opcion desconocida: $1" ;;
    esac
done

[ -z "$N" ] && error "Falta la opcion -crear <N>."
[[ "$N" =~ ^[0-9]+$ ]] || error "N debe ser un numero entero positivo ('$N' no es valido)."
N=$((10#$N))
[ "$N" -lt 1 ] && error "N debe ser mayor que 0."
[ "$N" -gt $MAX ] && error "No se pueden generar mas de $MAX usuarios distintos (01..99)."
[ -z "$ARCHIVO" ] && ARCHIVO="$ARCHIVO_DEF"

if [ ! -e "$ARCHIVO" ]; then
    touch "$ARCHIVO" 2>/dev/null || error "No se puede crear el archivo '$ARCHIVO'."
    echo "El archivo '$ARCHIVO' no existia: se ha creado."
fi
[ -f "$ARCHIVO" ] || error "'$ARCHIVO' no es un archivo regular."
[ -w "$ARCHIVO" ] || error "No se puede escribir en '$ARCHIVO'."

# Numeros ya usados en el archivo
declare -A USADO
EXISTENTES=0
while read -r usu _; do
    [ -z "$usu" ] && continue
    if [[ "$usu" =~ ^${NOMBRE}_([0-9]{2})$ ]]; then
        num=${BASH_REMATCH[1]}
        if [ -z "${USADO[$num]}" ]; then USADO[$num]=1; EXISTENTES=$((EXISTENTES+1)); fi
    fi
done < "$ARCHIVO"

if [ "$EXISTENTES" -ge "$N" ]; then
    echo "No se crean $N usuarios porque ya hay $EXISTENTES usuarios."
    exit 0
fi

FALTAN=$((N - EXISTENTES))
# Lista de numeros libres, desordenada
LIBRES=()
for i in $(seq -w 1 $MAX); do [ -z "${USADO[$i]}" ] && LIBRES+=("$i"); done
mapfile -t ELEGIDOS < <(printf '%s\n' "${LIBRES[@]}" | shuf -n "$FALTAN")

# Si el archivo no acaba en salto de linea, lo anadimos
[ -s "$ARCHIVO" ] && [ "$(tail -c1 "$ARCHIVO" | od -An -c | tr -d ' ')" != '\n' ] && echo >> "$ARCHIVO"

for num in "${ELEGIDOS[@]}"; do
    grupo=${GRUPOS[$((RANDOM % 3))]}
    cuota=$((RANDOM % 10 + 1))
    echo "${NOMBRE}_${num} ${grupo} ${cuota}" >> "$ARCHIVO"
done
echo "Habia $EXISTENTES usuarios: se han creado $FALTAN nuevos. '$ARCHIVO' tiene ahora $N usuarios."
