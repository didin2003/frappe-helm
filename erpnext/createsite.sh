#!/usr/bin/env bash
# create-sites.sh : create N Frappe sites in batches, reading credentials from Kubernetes secrets
set -uo pipefail

export NS="production"
export TARGET="deploy/production-erpnext-gunicorn"
export BENCH_DIR="/home/frappe/frappe-bench"
PREFIX="product"; export DOMAIN="test"
START=1; COUNT=20; PARALLEL=4
export APPS="erpnext hrms payments"

export DB_HOST="192.168.0.203"
export DB_PORT="3306"
export DB_ROOT_USER="frappe_admin"

# --- secret names and key names (adjust to match the key listing) ---
DB_SECRET="frappe-db-root";   DB_ROOT_KEY="db-root-password"
PX_SECRET="proxysql-sync"
PX_RADMIN_USER_KEY="radmin_user"; PX_RADMIN_PASS_KEY="radmin_password"
PX_SYNC_USER_KEY="sync_user";     PX_SYNC_PASS_KEY="sync_password"
ADMIN_SECRET="frappe-db-root";  ADMIN_PASS_KEY="admin-password"   # set a key name to use one shared Administrator password; empty = random per site

getsec() { kubectl get secret "$1" -n "$NS" -o jsonpath="{.data.$2}" | base64 -d; }

DB_ROOT_PASS="$(getsec "$DB_SECRET" "$DB_ROOT_KEY")"
[ -n "$DB_ROOT_PASS" ] || { echo "Could not read $DB_SECRET/$DB_ROOT_KEY"; exit 1; }
export DB_ROOT_PASS
SHARED_ADMIN_PASS=""
[ -n "$ADMIN_PASS_KEY" ] && SHARED_ADMIN_PASS="$(getsec "$ADMIN_SECRET" "$ADMIN_PASS_KEY")"
export SHARED_ADMIN_PASS

OUT_DIR="./site-run-$(date +%Y%m%d-%H%M%S)"
mkdir -p "$OUT_DIR" && chmod 700 "$OUT_DIR"; export OUT_DIR

create_site() {
  local site="$1" log="$OUT_DIR/$1.log" admin_pass
  admin_pass="${SHARED_ADMIN_PASS:-$(openssl rand -base64 24 | tr -d '/+=' | cut -c1-20)}"

  if kubectl exec -n "$NS" "$TARGET" -- test -d "$BENCH_DIR/sites/$site" 2>/dev/null; then
    echo "SKIP  $site (exists)" | tee -a "$OUT_DIR/summary.txt"; return 0
  fi

  local app_args=""; for a in $APPS; do app_args="$app_args --install-app $a"; done

  if printf '%s\n%s\n' "$DB_ROOT_PASS" "$admin_pass" | \
     kubectl exec -i -n "$NS" "$TARGET" -- bash -c "
       cd $BENCH_DIR; read -r ROOTP; read -r ADMINP
       bench new-site '$site' --db-host '$DB_HOST' --db-port '$DB_PORT' --mariadb-root-username '$DB_ROOT_USER' --mariadb-root-password \"\$ROOTP\" \
         --admin-password \"\$ADMINP\" --mariadb-user-host-login-scope='%' $app_args" >"$log" 2>&1
  then
    echo "OK    $site" | tee -a "$OUT_DIR/summary.txt"
    [ -z "$SHARED_ADMIN_PASS" ] && echo "$site,Administrator,$admin_pass" >> "$OUT_DIR/credentials.csv"
  else
    echo "FAIL  $site (see $log)" | tee -a "$OUT_DIR/summary.txt"
  fi
}
export -f create_site

for ((i=START; i<START+COUNT; i++)); do printf '%s%03d.%s\n' "$PREFIX" "$i" "$DOMAIN"; done \
  | xargs -P "$PARALLEL" -I{} bash -c 'create_site "$@"' _ {}

chmod 600 "$OUT_DIR/credentials.csv" 2>/dev/null
echo; sort "$OUT_DIR/summary.txt"; echo "Logs in $OUT_DIR"
