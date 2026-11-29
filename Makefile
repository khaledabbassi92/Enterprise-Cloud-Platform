.PHONY: up down clean test integration lint validate terraform-init terraform-apply security deploy-kind

up:
	docker compose up -d localstack
	python scripts/wait_for_localstack.py
	terraform -chdir=infrastructure/terraform init
	terraform -chdir=infrastructure/terraform apply -auto-approve
	docker compose up -d --build api

down:
	docker compose down

clean:
	docker compose down -v --remove-orphans

test:
	python -m pytest -q

integration:
	RUN_LOCALSTACK_TESTS=1 python -m pytest -q -m integration

lint:
	ruff check .

terraform-init:
	terraform -chdir=infrastructure/terraform init

terraform-apply:
	terraform -chdir=infrastructure/terraform apply

validate: test lint
	terraform -chdir=infrastructure/terraform fmt -check -recursive
	terraform -chdir=infrastructure/terraform validate

security:
	checkov -d . --quiet

deploy-kind:
	bash scripts/deploy-kind.sh
