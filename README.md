# Genie Ontology Readiness: instalador para Windows PowerShell

Script para instalar ou atualizar o [Genie Ontology Readiness](https://github.com/databricks-solutions/genie-ontology-readiness) a partir do Windows PowerShell 5.1, que não aceita `&&`.

## Instalar pelo workspace (sem CLI)

Notebook `install_genie_ontology_readiness.ipynb`: cria o app, faz o deploy from Git e aplica os grants. Sem Lakebase.

1. No workspace, clique em **Workspace** → ⋮ → **Import** → **URL** e cole:
   `https://raw.githubusercontent.com/rsanastacio/genie-ontology-readiness-windows-installer/main/install_genie_ontology_readiness.ipynb`
2. Conecte a serverless ou a um cluster.
3. Preencha os widgets (`warehouse_id`, `catalogs`, `apply_grants`) e rode célula a célula.
4. Confira na célula 4 `app_status: RUNNING` e a URL.

Grants em `system.access` e `system.query` exigem account admin. Sem isso, use `apply_grants = false` e passe o SQL impresso a quem tem.

## Instalar pelo PowerShell (com CLI)

### Pré-requisitos

| Item | Modo `Git` | Modo `Local` |
|---|---|---|
| [Databricks CLI](https://docs.databricks.com/aws/en/dev-tools/cli/install) autenticada (`databricks auth login --profile <perfil>`) | Sim | Sim |
| `CAN USE` em um SQL warehouse e permissão para criar Apps | Sim | Sim |
| Workspace acessa github.com | Sim | Não |
| Node.js LTS + acesso ao registry do npm | Não | Sim |
| Python 3.9+ (`python` ou `py`) | Não | Sim |

### Instalar

1. Clone o repo e entre na pasta:
   ```powershell
   git clone https://github.com/rsanastacio/genie-ontology-readiness-windows-installer.git
   cd genie-ontology-readiness-windows-installer
   ```
2. Rode o script (modo `Git`, padrão):
   ```powershell
   powershell -ExecutionPolicy Bypass -File .\install-gor.ps1 -Profile <perfil> -WarehouseId <warehouse-id> -Catalogs cat_a,cat_b -ApplyGrants
   ```
3. Confira que o script termina com `app_status: RUNNING` e mostra a URL.

Se o deploy pelo Git falhar porque o workspace não acessa o GitHub, rode com `-Mode Local`. O script baixa o zip da tag, faz o build do frontend, roda `bundle deploy -t prod` e `scripts\post_deploy.py`.

## Parâmetros

| Parâmetro | Padrão | Uso |
|---|---|---|
| `-Profile` | obrigatório | Perfil da Databricks CLI. |
| `-WarehouseId` | obrigatório | SQL warehouse do app (recurso `sql-warehouse`). |
| `-Mode` | `Git` | `Git` ou `Local`. |
| `-AppName` | `genie-ontology-readiness` | Nome do app. No modo `Local`, o bundle fixa esse nome. |
| `-GitTag` | `v1.5.1` | Release do upstream. |
| `-Catalogs` | vazio | Catálogos que recebem grant (modo `Git`) ou `ASSESS_CATALOGS` (modo `Local`). |
| `-ApplyGrants` | desligado | Modo `Git`: executa os grants no warehouse. Sem ele, só grava `grants-<app>.sql`. |
| `-UseLakebase` | desligado | Modo `Local`: histórico em Lakebase Autoscaling (`USE_LAKEBASE=true`). |

## Atualizar

Rode o mesmo comando com a nova tag em `-GitTag`. Se o app já existe, o script só faz o deploy do código.

## Gotchas

- Os grants em `system.*` exigem um usuário com `MANAGE` nesses schemas (normalmente metastore admin). Sem eles, alguns sinais aparecem como indisponíveis.
- O pilar Domains só recebe nota se um account admin der `MANAGE DISCOVER` ao service principal do app em **Discover** → ⋮ → **Manage Domains** → **Permissions**. Não existe SQL para isso.
- Mantenha o `install-gor.ps1` em UTF-8 com BOM. Sem o BOM, o PowerShell 5.1 lê os acentos como ANSI.
