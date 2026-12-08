# 02 — Gerenciar serviços por `systemctl` e logs por `journalctl`

**Trilha:** 3.7 Linux Server (`🔴 Núcleo`)  
**Status:** `[x]` Validado em 2026-12-06  
**Referências no vault:** [[Roadmap - Observabilidade v3#^r37-02|Checkbox no Roadmap]] · [[Plano de Estudos - Observabilidade v2#^c37-02|Conteúdo no Plano V2]]

---

## 1. Conceitos-chave

### O papel do `systemd` e do `journald`
- Serviços modernos em Linux são gerenciados pelo **`systemd`** (processo inicial PID 1 em servidores e VMs; não disponível como PID 1 em contêineres `docker run ubuntu:24.04 bash` comuns).
- Nem todo serviço grava arquivo de texto próprio em `/var/log/`. A saída padrão (`stdout`/`stderr`) e os eventos de ciclo de vida do `systemd` (início, queda, `exit-code`) são capturados pelo **`journald`** em um diário binário central, consultado com **`journalctl`**.
- `systemctl status <serviço>` mostra apenas uma foto do estado atual e cerca de **10 últimas linhas** — para investigar o histórico completo ou janelas anteriores de tempo, usa-se `journalctl`.

### `enable` vs. `start` (erro comum)
- **`systemctl enable <serviço>`:** configura o serviço para iniciar **automaticamente no próximo boot**. **Não** liga o serviço na sessão atual.
- **`systemctl start <serviço>`:** inicia o serviço **agora**.
- **`systemctl enable --now <serviço>`:** habilita no boot **e** inicia imediatamente.

---

## 2. Comandos e cuidados operacionais

### `systemctl` — Ciclo de vida de serviços
- `systemctl status <serviço> --no-pager`: mostra estado (`active (running)`, `inactive (dead)`, `failed`), habilitação (`enabled`/`disabled`), PID e últimas linhas de log.
- `systemctl start <serviço>` / `stop <serviço>`: inicia ou para o serviço na sessão atual.
- `systemctl restart <serviço>` vs. `reload <serviço>`: `restart` reinicia o processo (muda PID); `reload` recarrega a configuração sem derrubar o processo (quando suportado).
- `systemctl daemon-reload`: obrigatório sempre que um arquivo `.service` é criado ou editado no disco antes de iniciar/reiniciar.
- `systemctl is-active <serviço>` / `is-enabled <serviço>`: retorna estado curto e código de saída para scripts e monitoramento (ex.: Zabbix).
- Em serviços de sistema (produção/VM), usa-se `sudo systemctl ...` (arquivos em `/etc/systemd/system/`). Em serviços isolados do usuário atual, usa-se `systemctl --user ...` (arquivos em `~/.config/systemd/user/`).

### `journalctl` — Consulta de logs
- `journalctl -u <serviço> --since "30 minutes ago"`: filtra logs de uma unit do sistema na janela de tempo informada.
- `journalctl -u <serviço> -f`: acompanha novos logs em tempo real (`Ctrl+C` para sair).
- `journalctl -u <serviço> -b`: restringe ao boot atual.
- `journalctl -u <serviço> -p err`: filtra mensagens com prioridade de erro ou superior.
- `--no-pager`: imprime tudo direto no terminal sem abrir o paginador.
- **Pegadinha observada na prática (Ubuntu/Linux Mint):**
  - `journalctl --user -u <serviço>` procura arquivos separados `user-<UID>.journal` e pode retornar `No journal files were found. -- No entries --.` quando o `journald` grava tudo no `system.journal`.
  - Para consultar uma unit de usuário gravada no `system.journal`, usa-se **`journalctl --user-unit=<serviço>`** (ou com `sudo` caso o usuário não pertença aos grupos `adm` ou `systemd-journal`).
  - Sem `-u` (ou `--user-unit=`), passar o nome do serviço solto não filtra a unidade, e `-t` filtra por identificador/tag de syslog (não por tempo).

---

## 3. Laboratório executado (serviço de usuário isolado)

**Unidade de laboratório:** `~/.config/systemd/user/coletor-lab.service` apontando para `/tmp/coletor-lab/coleta.sh` (falha proposital na ausência de `/tmp/coletor-lab/config.env`, depois corrigida e habilitada com `systemctl --user enable --now coletor-lab`).

### Evidências observadas no terminal
```text
Dec 06 14:02:03 vivobook15 systemd[2385]: Started Servico de laboratorio - Coletor de Metricas.
Dec 06 14:02:03 vivobook15 bash[76707]: [INFO] Verificando configuracao...
Dec 06 14:02:03 vivobook15 bash[76707]: [ERRO] Arquivo /tmp/coletor-lab/config.env nao encontrado!
Dec 06 14:02:03 vivobook15 systemd[2385]: coletor-lab.service: Main process exited, code=exited, status=1/FAILURE
Dec 06 14:02:03 vivobook15 systemd[2385]: coletor-lab.service: Failed with result 'exit-code'.
Dec 06 14:17:26 vivobook15 systemd[2385]: Started Servico de laboratorio - Coletor de Metricas.
Dec 06 14:17:26 vivobook15 bash[90747]: /tmp/coletor-lab/coleta.sh: line 2: [INFO] Iniciando coletor-lab v1.0...: command not found
Dec 06 14:17:26 vivobook15 bash[90746]: [INFO] Verificando configuracao...
Dec 06 14:17:26 vivobook15 bash[90746]: [INFO] Coleta OK - 14:17:26
```

- Monitoramento ao vivo com `journalctl --user-unit=coletor-lab -f`:
  `Dec 06 14:19:46 vivobook15 bash[90746]: [INFO] Coleta OK - 14:19:46`
- Verificações finais: `systemctl --user is-active coletor-lab` retornou `active` e `systemctl --user status coletor-lab --no-pager` mostrou `Active: active (running)`.

---

## 4. Mini-cenário de transferência (para revisão futura)

Um analista editou `/etc/systemd/system/api-pedidos.service` e rodou apenas `sudo systemctl enable api-pedidos`. Depois:
- `systemctl is-active api-pedidos` retornou `inactive`
- `systemctl is-enabled api-pedidos` retornou `enabled`
- Apareceu aviso de que o arquivo da unit mudou no disco.

**Por que e como resolver:**
- Ficou `enabled` e `inactive` porque `enable` agenda o início apenas para o próximo boot e não inicia o processo na sessão atual.
- Sequência correta de recuperação:
  1. `sudo systemctl daemon-reload` (reler o `.service` alterado no disco)
  2. `sudo systemctl start api-pedidos` (ou `restart`, para iniciar agora)
  3. `sudo journalctl -u api-pedidos -f` (acompanhar os logs ao vivo e confirmar que subiu sem erros)
