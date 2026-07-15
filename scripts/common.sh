#!/bin/bash

# ============================================================================
# vizsciflow-deployment — configuration + toolkit hook functions.
# Thin wrapper over deployment-toolkit. Never modify the toolkit; everything
# project-specific lives in THIS file (per the Deployment Standard).
# ============================================================================

export RED='\033[0;31m'
export GREEN='\033[0;32m'
export YELLOW='\033[1;33m'
export BLUE='\033[0;34m'
export NC='\033[0m'

COMMON_SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export PROJECT_ROOT="$(cd "$COMMON_SCRIPT_DIR/.." && pwd)"
export SCRIPTS_DIR="$PROJECT_ROOT/scripts"
export COMPOSE_DIR="$PROJECT_ROOT/compose"
export ENV_DIR="$PROJECT_ROOT/env"
export LOGS_DIR="$PROJECT_ROOT/logs"
export REPOS_DIR="$PROJECT_ROOT/repos"

# Default; set_project_name re-sets this per environment.
export COMPOSE_PROJECT_NAME="vizsciflow-dev"

set_project_name() {
    local environment=${1:-dev}
    export COMPOSE_PROJECT_NAME="vizsciflow-${environment}"
}

# ============================================================================
# Service discovery from repos/common.conf (REPO_* suffixes = compose services)
# ============================================================================

get_service_prefixes() {
    local repos_common="$REPOS_DIR/common.conf"
    if [ ! -f "$repos_common" ]; then
        print_error "Repository configuration not found: $repos_common"
        return 1
    fi
    grep -E '^REPO_[A-Z_]+=' "$repos_common" | sed 's/^REPO_\([A-Z_]*\)=.*/\1/'
}

get_service_display_name() {
    local var_prefix="$1"
    local repos_common="$REPOS_DIR/common.conf"
    local display_name=$(grep -B1 "^REPO_${var_prefix}=" "$repos_common" | grep "# SERVICE:" | sed 's/# SERVICE: //')
    if [ -z "$display_name" ]; then
        display_name=$(echo "$var_prefix" | tr '_' ' ')
    fi
    echo "$display_name"
}

for_each_service() {
    local callback=$1; shift
    for var_prefix in $(get_service_prefixes); do
        "$callback" "$(get_service_display_name "$var_prefix")" "$var_prefix" "$@"
    done
}

# ============================================================================
# Output helpers
# ============================================================================

print_status()  { echo -e "${BLUE}[INFO]${NC} $1"; }
print_success() { echo -e "${GREEN}[SUCCESS]${NC} $1"; }
print_warning() { echo -e "${YELLOW}[WARNING]${NC} $1"; }
print_error()   { echo -e "${RED}[ERROR]${NC} $1"; }

check_docker() {
    command -v docker &>/dev/null || { print_error "Docker is not installed."; exit 1; }
    docker info &>/dev/null || { print_error "Docker daemon not running / no permission."; exit 1; }
    docker compose version &>/dev/null || { print_error "Docker Compose plugin missing."; exit 1; }
}

# ============================================================================
# Environment / repos loading
# ============================================================================

load_env_files() {
    local environment=$1
    [ -z "$environment" ] && { print_error "Environment not specified"; exit 1; }
    local env_path="$ENV_DIR/$environment"
    [ -d "$env_path" ] || { print_error "Env dir not found: $env_path (copy from env/examples/)"; exit 1; }
    set_project_name "$environment"
    load_repos_config "$environment"
    derive_image_tags "$environment"
    for env_file in "$env_path"/*.env; do
        # app.env is the backend's Flask config (from_pyfile format), mounted
        # into the container — not a shell env file, so never source it here.
        [ "$(basename "$env_file")" = "app.env" ] && continue
        [ -f "$env_file" ] && { set -a; source "$env_file"; set +a; }
    done
}

load_repos_config() {
    local environment=$1
    [ -f "$REPOS_DIR/common.conf" ] && source "$REPOS_DIR/common.conf"
    [ -f "$REPOS_DIR/${environment}.conf" ] && source "$REPOS_DIR/${environment}.conf"
}

# Branch-derived image tags: master -> "latest", any other branch -> branch name.
# Exports <PREFIX>_IMAGE_TAG so the branch config is the single source of truth.
derive_image_tags() {
    local prefix branch_var branch tag
    local default_branch="${DEFAULT_BRANCH:-master}"
    for prefix in $(get_service_prefixes); do
        branch_var="BRANCH_${prefix}"
        branch="${!branch_var:-$default_branch}"
        [ "$branch" = "master" ] && tag="latest" || tag="$branch"
        export "${prefix}_IMAGE_TAG=$tag"
    done
}

get_compose_file() {
    case "$1" in
        dev)            echo "$COMPOSE_DIR/docker-compose.dev.yml" ;;
        staging|prod)   echo "$COMPOSE_DIR/docker-compose.prod.yml" ;;
        *) print_error "Unknown environment: $1"; exit 1 ;;
    esac
}

get_compose_env_file() {
    local env_file="$ENV_DIR/$1/common.env"
    [ -f "$env_file" ] || { print_error "Compose env file not found: $env_file"; exit 1; }
    echo "$env_file"
}

validate_environment() {
    [[ "$1" == "dev" || "$1" == "staging" || "$1" == "prod" ]] || \
        { print_error "Invalid environment: $1 (use dev|staging|prod)"; exit 1; }
}

is_production_like() { [[ "$1" == "prod" || "$1" == "staging" ]]; }
get_ssl_type()       { [ "$1" = "dev" ] && echo "self-signed" || echo "letsencrypt"; }

# ============================================================================
# Toolkit hooks
# ============================================================================

get_project_name()           { echo "VizSciFlow"; }
get_supported_environments() { echo "dev staging prod"; }

# No per-product nginx: the frontend (gunicorn) is the HTTP edge and registers
# directly on central-proxy-net in prod.
has_nginx_templates()        { return 1; }

# compose service name -> container name (frontend -> vizsciflow-frontend)
get_container_name()         { echo "vizsciflow-${1}"; }

get_required_scripts()       { echo "common.sh smoke.sh"; }

# Bootstrap: infra up -> DB migrate. (Seed is manual: see docs.)
bootstrap_infra()   { "$PROJECT_ROOT/../deployment-toolkit/scripts/up.sh" "${1:-dev}"; sleep 8; }
bootstrap_migrate() {
    local env="${1:-dev}"
    docker exec "$(get_container_name backend)" \
        /home/venvs/.venv/bin/flask db upgrade 2>/dev/null || \
        print_warning "flask db upgrade skipped/failed (run migrations manually if needed)"
}
bootstrap_seed()    { return 0; }
bootstrap_cleanup() { return 0; }

# ./deploy.sh create-admin [env] -> create/promote a system administrator.
# VizSciFlow uses its OWN Flask auth (NOT TOAuth), so we override the toolkit's
# default TOAuth flow: defining create_admin_hook() makes create-admin.sh
# delegate entirely to us (it never calls get_toauth_service_container). The
# biowl backend models RBAC via roles.permissions (Administrator == 0xff); we
# create-or-find the user through the app's usermanager, then promote it to the
# Administrator role. Idempotent — safe to re-run for the same email.
create_admin_hook() {
    local environment="${1:-dev}"
    local container
    container="$(get_container_name backend)"

    if ! docker ps --format '{{.Names}}' | grep -qx "$container"; then
        print_error "Backend container '$container' is not running — start the stack first: ./deploy.sh up $environment"
        return 1
    fi

    echo "============================================================================"
    echo "Create System Administrator ($environment) — $(get_project_name)"
    echo "============================================================================"
    local email username password
    read -r  -p "Enter admin email: " email
    read -r  -p "Enter admin username: " username
    read -rs -p "Enter admin password: " password
    echo ""
    if [ -z "$email" ] || [ -z "$username" ] || [ -z "$password" ]; then
        print_error "email, username and password are all required"
        return 1
    fi

    local output
    if ! output=$(docker exec \
        -e _VSF_EMAIL="$email" \
        -e _VSF_USERNAME="$username" \
        -e _VSF_PASSWORD="$password" \
        "$container" /home/venvs/.venv/bin/python -c '
import os, sys
from app import app, db
from app.objectmodel.models.rdb import Role
from app.managers.usermgr import usermanager

email = os.environ["_VSF_EMAIL"]
username = os.environ["_VSF_USERNAME"]
password = os.environ["_VSF_PASSWORD"]

with app.app_context():
    try:
        Role.insert_roles()  # idempotent: ensures the Administrator (0xff) role exists
        admin_role = Role.query.filter_by(permissions=0xff).first()
        if admin_role is None:
            print("ERROR:Administrator role missing after insert_roles()", file=sys.stderr)
            sys.exit(1)
        user = usermanager.get_by_email(email)
        action = "UPDATED"
        if user is None:
            # create_user() only constructs the model; we add + commit ourselves
            user = usermanager.create_user(email=email, username=username, password=password)
            action = "CREATED"
        user.role = admin_role
        user.confirmed = True
        db.session.add(user)
        db.session.commit()
        print(action + ":id=" + str(user.id))
    except Exception as e:
        db.session.rollback()
        print("ERROR:" + str(e), file=sys.stderr)
        sys.exit(1)
' 2>&1); then
        print_error "Admin creation failed:"
        echo "$output" >&2
        return 1
    fi

    print_success "Administrator ready ($(echo "$output" | grep -E '^(CREATED|UPDATED):' | tail -1))"
    echo "  Email:    $email"
    echo "  Username: $username"
    echo "  Login:    http://localhost:${FRONTEND_PORT:-5000}/"
    return 0
}

# ./deploy.sh smoke [env] -> mandatory end-to-end smoke suite
handle_project_command() {
    case "$1" in
        smoke) "$SCRIPTS_DIR/smoke.sh" "${2:-dev}"; return 0 ;;
        *) return 1 ;;
    esac
}

show_usage() {
    cat << 'EOF'
VizSciFlow Deployment
=====================

Usage: ./deploy.sh [COMMAND] [ENVIRONMENT] [OPTIONS]

Core:    up | down [-v] | restart | logs | ps | status | shell
Build:   build | rebuild | pull-code | pull-images
Platform: bootstrap | verify-system
Testing: smoke   <- end-to-end smoke suite

Environments: dev (default) | staging | prod

First-time setup:
  cp env/examples/*.env env/dev/     # then fill in real values
  ./deploy.sh up dev
  ./deploy.sh smoke dev
EOF
}
