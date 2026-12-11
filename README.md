# cluster_hpc

Rol de Ansible que despliega un clúster HPC sobre Ubuntu Server (probado en 26.04) con un servidor y varios nodos de cálculo:

| Componente | Servidor (`servidor`) | Nodos (`nodos`) |
|---|---|---|
| LDAP | slapd (`dc=ldap,dc=<nombre>,dc=local`), OUs `usuarios` y `grupos`, esquema `quotaMB`, usuarios aleatorios `<nombre>_XX` en los grupos A, B y C | — |
| Cliente LDAP | nslcd (NSS + PAM) | nslcd (NSS + PAM) |
| NFS | exporta `/home` y `/export/apps` | autofs monta `/home/<usuario>` y `/export/apps` |
| SSH | claves de cada usuario en su home (compartido); `ssh_known_hosts` común | ídem |
| Slurm | munge + slurmctld | munge + slurmd |
| Environment Modules | módulo `test` en `/export/apps/modulefiles` | ídem |

## Instalación

```bash
ansible-galaxy role install joorgedd.cluster_hpc
```

## Inventario y playbook de ejemplo

`hosts`:
```ini
[servidor]
compute-0-0 ansible_connection=local

[nodos]
compute-0-[1:3]

[all:vars]
ansible_user=root
```

`site.yml`:
```yaml
- hosts: all
  become: true
  roles:
    - joorgedd.cluster_hpc
```

```bash
ansible-playbook -i hosts site.yml
```

## Variables principales (`defaults/main.yml`)

| Variable | Por defecto |
|---|---|
| `cluster_nombre` | `jdominguez` |
| `cluster_num_usuarios` | `30` |
| `cluster_red` | `172.16.0.0/16` |
| `ldap_admin_password` | `ldapadmin` |
| `slurm_colas` | `dominguez1` = compute-0-1, `dominguez2` (por defecto) = compute-0-[2-3] |

Las CPU y la memoria de cada nodo en `slurm.conf` se sacan de los *facts* de Ansible.

## Notas

- En Ubuntu 26.04 el perfil AppArmor `unix-chkpwd` impide que PAM consulte a nslcd; el rol añade la excepción en `/etc/apparmor.d/local/unix-chkpwd`.
- Se desinstala `nscd` porque guarda en caché las respuestas negativas.
- El rol es idempotente: una segunda ejecución no cambia nada.

## Licencia

MIT
