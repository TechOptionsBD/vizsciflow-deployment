# VizSciFlow deployment — docs

## Architecture

Two services split out of the former monolith, plus infra:

- **frontend** (`vizsciflow-frontend`) — Flask presentation edge. Owns templates
  and static, renders the workflow shell, and reverse-proxies data/auth to the
  backend. Lean `python:3.10-slim` image (~240 MB).
- **backend** (`vizsciflow-backend`) — Flask API + auth + DSL engine. Multi-stage
  image (~1.9 GB).
- **celery** — worker; reuses the backend image.
- **postgres** (`vizsciflowdb`), **redis** (`vizsciflowredis`).

The frontend and backend share `SECRET_KEY` so the flask-login session cookie is
valid on both. Full split rationale lives in the backend repo at
`docs/frontend-backend-split.md`.

## Networking

- All services share `vizsciflownetwork`. Network aliases (`vizsciflowdb`,
  `vizsciflowredis`, `vizsciflow-backend`) keep the app's existing hostnames
  resolvable without changing application config.
- **Prod:** no service publishes host ports. The frontend also joins the external
  `central-proxy-net`; `central-reverse-proxy` (owner of :80/:443) routes
  `${DOMAIN}` → `vizsciflow-frontend:5000`.

## Common operations

```bash
./deploy.sh up dev            # build (dev) / pull (prod) + start
./deploy.sh ps dev            # status
./deploy.sh logs dev backend  # tail a service
./deploy.sh smoke dev         # end-to-end smoke suite
./deploy.sh down dev          # stop (add -v to drop volumes)
```

## Database seeding

The backend ships an unseeded schema. To create the function library, roles, and
users, run the app's seeder inside the backend container (see the backend repo).
In dev this stack reuses the host `~/.docker/postgres` volume, so an
already-seeded database persists across restarts.

## CI/CD

Each service repo builds and pushes its own image on `master` → `:latest`
(`${{ secrets.DOCKERHUB_USERNAME }}/vizsciflow-<svc>`). This deployment repo only
pulls those images for staging/prod; it does not build them in CI.
