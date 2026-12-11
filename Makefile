COMPOSE = docker compose --env-file frontend/.env.local

.PHONY: build up down logs test db-start db-test

build:    ## Build the backend and frontend images
	$(COMPOSE) build

up:       ## Run the app in containers (backend :8000, frontend :3000)
	$(COMPOSE) up --build

down:     ## Stop and remove the containers
	$(COMPOSE) down

logs:     ## Follow the container logs
	$(COMPOSE) logs -f

test:     ## Backend and frontend unit tests (needs backend/requirements-dev.txt)
	python -m pytest -q
	cd frontend && npm run lint && npm run typecheck && npm test

db-start: ## Local Supabase with the schema applied
	supabase start

db-test:  ## Database security tests against the local Supabase
	scripts/run_sql_tests.sh
