# Deploy Claims IQ to Azure Container Apps

Bash scripts that use only the Azure CLI. Run them from Git Bash, WSL or Linux. Each script checks whether its resource exists and skips it if so, so you can re-run any of them.

```
claims-iq/             PROJECT_ROOT: found automatically (nearest parent with backend/ and frontend/); override in deploy.env
  backend/             Dockerfile, built into the claims-backend image
  frontend/            Dockerfile, built into the claims-frontend image
```

```
browser --https--> frontend app (nginx, public) --http, /api/--> backend app (uvicorn, internal only)
```

## Run it

```bash
az login
cd test-data/scripts/deployments
cp deploy.env.example deploy.env      # set SEED_USER_EMAIL and SEED_USER_PASSWORD at least
bash run-all.sh                       # steps 1-6 (use bash, not sh); or run them one at a time:
```

| Script | Does |
|---|---|
| `01-create-resource-group.sh` | Installs the `containerapp` CLI extension, registers resource providers, creates the resource group |
| `02-create-registry.sh` | Creates the container registry (Basic) and enables its admin user for image pulls |
| `03-create-log-analytics.sh` | Creates the Log Analytics workspace |
| `04-create-container-app-env.sh` | Creates the Container Apps environment |
| `05-deploy-backend.sh` | Builds `backend/` in the registry (`az acr build`, no local Docker), creates or updates the backend app |
| `06-deploy-frontend.sh` | Builds `frontend/` the same way, creates or updates the frontend app and prints its URL |
| `99-delete-all.sh` | Deletes the resource group after you type its name |

To ship a code change, run only `05` (backend) or `06` (frontend). Each makes a new revision tagged with the time.

`config.sh` holds the names and shared helpers. Defaults can be overridden in `deploy.env`; see `deploy.env.example`.

## Things to know

- **The backend runs as one replica.** Jobs run in memory and the default database is SQLite in the container, so scaling out would split the data. The container disk is lost when the app restarts or is redeployed (users, uploads and analyses with it; the seed user is recreated). For data that lasts, set `DATABASE_URL` to a Postgres database; uploads still live on the container disk.
- **Secrets** (`AUTH_SECRET`, seed password, OpenAI key, `DATABASE_URL`) are stored as Container App secrets and passed in as `secretref`. `AUTH_SECRET` is generated once and kept on later runs. `deploy.env` is ignored by Git.
- **LLM settings** are read from `backend/.env` when not in `deploy.env`.
- **Deploy the backend before the frontend.** nginx resolves the backend name when it starts and exits if it can't.
- The frontend's `nginx.conf.template` forwards the upstream's own `Host` header (`$proxy_host`), because the Container Apps ingress routes by host name.

## Azure policy limits

Some subscriptions only allow certain sizes. The defaults fit the EXL policy: region eastus/eastus2/canadacentral, CPU 0.5-2, memory written like `1Gi` or `2Gi` (not `2.0Gi`), min replicas 1, max replicas 5 or fewer. If `az containerapp create` fails with `RequestDisallowedByPolicy`, check these first (`BACKEND_CPU`, `BACKEND_MEMORY`, `LOCATION`).
