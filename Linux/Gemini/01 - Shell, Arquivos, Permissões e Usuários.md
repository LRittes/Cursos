# 01 — Navegar shell, arquivos, permissões e usuários

**Trilha:** 3.7 Linux Server (`🔴 Núcleo`)  
**Status:** `[x]` Validado em 2026-12-06  
**Referências no vault:** [[Roadmap - Observabilidade v3#^r37-01|Checkbox no Roadmap]] · [[Plano de Estudos - Observabilidade v2#^c37-01|Conteúdo no Plano V2]]

---

## 1. Conceitos-chave

### Modelo de permissões no Linux
- As permissões padrão **não ficam guardadas em uma tabela global por usuário**. Elas ficam armazenadas **em cada pasta e em cada arquivo**.
- Para diagnosticar qualquer `Permission denied`, sempre cruzamos dois lados:
  1. **Quem é o usuário e quais são seus grupos:** `whoami`, `id <usuario>`
  2. **Quem é o dono, o grupo e quais bits (`rwx`) existem em cada pasta do caminho e no arquivo alvo:** `ls -ld <pasta>` e `ls -la <caminho>`

### Ordem de avaliação (regra da primeira correspondência)
O kernel verifica nesta ordem e **para no primeiro que bater**:
1. **Dono (`u`):** se o usuário é o dono, valem apenas os 3 primeiros bits (mesmo que o grupo tenha mais permissão).
2. **Grupo (`g`):** se não é o dono, mas pertence ao grupo dono, valem os 3 bits do meio.
3. **Outros (`o`):** caso contrário, valem os 3 últimos bits.

### Diferença entre arquivo e diretório (`r`, `w`, `x`)

| Permissão | Valor octal | Em arquivo | Em diretório (pasta) |
|---|---:|---|---|
| `r` | `4` | Ler o conteúdo | Listar os nomes dentro da pasta (`ls`) |
| `w` | `2` | Alterar o conteúdo | Criar, apagar ou renomear itens dentro da pasta |
| `x` | `1` | Executar como programa/script *(shell script também precisa de `r`)* | **Entrar/atravessar** a pasta (`cd` e acesso a arquivos internos) |

---

## 2. Comandos e cuidados operacionais

### Navegação e inspeção
- `pwd`: mostra o diretório atual.
- `cd <caminho>`: muda de diretório.
- **Caminho relativo vs. absoluto:**
  - `etc/coletor/` (sem `/` inicial) é **relativo** ao diretório atual (só funciona em `/`).
  - `/etc/coletor/` (com `/` inicial) é **absoluto** e funciona de qualquer lugar.
- `ls -ld /pasta`: mostra as permissões da **própria pasta** (em vez de listar o que há dentro).
- `ls -la /pasta`: lista todos os arquivos (inclusive ocultos) com permissões, dono e grupo.

### `chown` vs. `chmod`
- **`chown` (*change owner*):** altera **quem** é dono e/ou grupo.
  - Ex.: `chown root:coletor /etc/coletor/config.yml`
  - Ex. recursivo: `chown -R coletor:coletor /var/log/coletor`
  - **Pegadinha aprendida na prática:** `chown 774 arquivo` **não** altera permissões `rwx` — o `chown` interpreta `774` como **UID numérico** do dono!
- **`chmod` (*change mode*):** altera **o que** pode ser feito.
  - **Simbólico:** `chmod g+x arquivo`, `chmod g+w pasta`
  - **Numérico (octal):**
    - `7` (`rwx` = 4+2+1)
    - `6` (`rw-` = 4+2)
    - `5` (`r-x` = 4+1)
    - `4` (`r--` = 4)
    - `0` (`---` = 0)
  - **Atenção à ordem:** rodar `chmod g+x` enquanto o grupo ainda é `root` libera execução para `root`, e o usuário `coletor` continua recebendo `Permission denied`.

### Segurança e teste realista (menor privilégio)
- **Não testar serviços como `root`:** `root` ignora permissões comuns e mascara falhas reais. Testar com o usuário do serviço: `su -s /bin/bash coletor -c "/opt/coletor/coleta.sh"` (ou `sudo -u ...`).
- **Não usar `chmod 777`:** expõe configurações/credenciais para leitura de qualquer usuário e permite alteração maliciosa de scripts.
- Padrão aplicado ao cenário:
  - Script (`/opt/coletor/coleta.sh`): `root:coletor` com `750` (`-rwxr-x---`) — `coletor` lê e executa, sem poder alterar o código.
  - Configuração (`/etc/coletor/config.yml`): `root:coletor` com `640` (`-rw-r-----`) — `coletor` apenas lê; outros usuários não têm acesso.
  - Log (`/var/log/coletor/app.log`): `root:coletor` com `660` (`-rw-rw----`) — `coletor` consegue escrever no arquivo existente. *(Caso o processo precise criar novos arquivos na pasta, a pasta também precisa de `w` para ele.)*

---

## 3. Laboratório executado (ambiente isolado)

**Ambiente:** contêiner descartável `docker run --rm -it ubuntu:24.04 bash`

### Setup do cenário com falha proposital
```bash
useradd -r -s /usr/sbin/nologin coletor
mkdir -p /opt/coletor /etc/coletor /var/log/coletor
printf '#!/bin/bash\ncat /etc/coletor/config.yml >> /var/log/coletor/app.log\necho "Coleta OK"\n' > /opt/coletor/coleta.sh
echo "intervalo=30s" > /etc/coletor/config.yml
touch /var/log/coletor/app.log

chown -R root:root /opt/coletor /etc/coletor /var/log/coletor
chmod 750 /opt/coletor /etc/coletor /var/log/coletor
chmod 640 /opt/coletor/coleta.sh /etc/coletor/config.yml /var/log/coletor/app.log
```

### Correção final aplicada
```bash
chown root:coletor /opt/coletor /opt/coletor/coleta.sh
chown root:coletor /etc/coletor /etc/coletor/config.yml
chown root:coletor /var/log/coletor /var/log/coletor/app.log

chmod 750 /opt/coletor /etc/coletor /var/log/coletor
chmod 750 /opt/coletor/coleta.sh
chmod 640 /etc/coletor/config.yml
chmod 660 /var/log/coletor/app.log
```

### Evidência observada no terminal
```text
root@8c68f76629dc:/# su -s /bin/bash coletor -c "/opt/coletor/coleta.sh"
Coleta OK
root@8c68f76629dc:/# cat /var/log/coletor/app.log
intervalo=30s
intervalo=30s
intervalo=30s
root@8c68f76629dc:/# ls -la /opt/coletor /etc/coletor /var/log/coletor
/etc/coletor:
total 16
drwxr-x--- 2 root coletor 4096 Dec  6 02:01 .
drwxr-xr-x 1 root root    4096 Dec  6 02:01 ..
-rw-r----- 1 root coletor   14 Dec  6 02:01 config.yml

/opt/coletor:
total 12
drwxr-x--- 2 root coletor 4096 Dec  6 02:01 .
drwxr-xr-x 1 root root    4096 Dec  6 02:01 ..
-rwxr-x--- 1 root coletor   85 Dec  6 02:01 coleta.sh

/var/log/coletor:
total 12
drwxr-x--- 2 root coletor 4096 Dec  6 02:01 .
drwxr-xr-x 1 root root    4096 Dec  6 02:01 ..
-rw-rw---- 1 root coletor   42 Dec  6 02:57 app.log
```

---

## 4. Mini-cenário de transferência (para revisão futura)

Dado o usuário:
```text
uid=112(zabbix) gid=118(zabbix) groups=118(zabbix),4(adm)
```
E as permissões:
```text
drwxr-x--- 2 root   adm    4096 Dec  6 03:00 /var/log/app
-rw-r----- 1 root   adm    2048 Dec  6 03:00 /var/log/app/audit.log
----r----- 1 zabbix adm    1024 Dec  6 03:00 /var/log/app/extra.log
```

- **`audit.log`:** `zabbix` **consegue ler**, pois pertence ao grupo `adm` (que tem `r-x` na pasta `/var/log/app` e `r--` no arquivo).
- **`extra.log`:** `zabbix` **não consegue ler**, porque é o **dono** do arquivo e o dono está com `---` (`0`); como a regra avalia dono antes de grupo, o `r--` de `adm` não é usado.
- **Criar novos arquivos em `/var/log/app`:** como a pasta está `drwxr-x--- root adm`, falta permissão de escrita (`w`) na pasta para o grupo `adm` (ex.: `chmod g+w /var/log/app` ou tornar `zabbix` dono da pasta, dependendo do isolamento desejado).
