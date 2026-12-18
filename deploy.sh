#!/usr/bin/env bash
# I run this after terraform apply.
set -euo pipefail
cd "$(dirname "$0")"

# I read the IPs from Terraform because they can change after a rebuild.
web_public_ip=$(terraform -chdir=terraform output -raw web_public_ip)
web_private_ip=$(terraform -chdir=terraform output -raw web_private_ip)
worker_ip=$(terraform -chdir=terraform output -raw worker_private_ip)
data_ip=$(terraform -chdir=terraform output -raw data_private_ip)
key=./votingapp.pem
ssh_options=(-i "$key" -o IdentitiesOnly=yes -o ConnectTimeout=10)
jump_options=(-o "ProxyCommand=ssh -i $key -o IdentitiesOnly=yes -o ConnectTimeout=10 -W %h:%p ubuntu@$web_public_ip")

ssh_web() {
  ssh "${ssh_options[@]}" "ubuntu@$web_public_ip" "$@"
}

ssh_private() {
  local host=$1
  shift
  ssh "${ssh_options[@]}" "${jump_options[@]}" "ubuntu@$host" "$@"
}

check_ssh() {
  # I check access first and verify new SSH fingerprints before accepting them.
  ssh_web true
  ssh_private "$data_ip" true
  ssh_private "$worker_ip" true
}

write_env_file() {
  local path=$1
  shift
  # I send secrets through SSH input and save them in a root-only file.
  "$@" "sudo sh -c 'umask 077; touch \"\$1\" && chmod 600 \"\$1\" && cat > \"\$1\"' sh $path"
}

deploy_data() {
  echo "Setting up Redis and PostgreSQL on the data server ($data_ip)..."
  ssh_private "$data_ip" \
    bash -s -- "$data_ip" "$web_private_ip" "$worker_ip" <<'DATA'
set -euo pipefail
data_ip=$1
web_ip=$2
worker_ip=$3
sudo apt-get update
sudo apt-get install -y redis-server postgresql openssl

# I save the passwords so I can reuse them on the next run.
sudo install -d -m 0700 /etc/votingapp
if ! sudo test -s /etc/votingapp/data-secrets; then
  { openssl rand -hex 32; openssl rand -hex 32; } |
    sudo sh -c 'umask 077; cat > "$1"' sh /etc/votingapp/data-secrets
fi
readarray -t passwords < <(sudo cat /etc/votingapp/data-secrets)
redis_password=${passwords[0]}
db_password=${passwords[1]}

sudo sed -i -E '/^[[:space:]]*(bind|requirepass|protected-mode)[[:space:]]/d' /etc/redis/redis.conf
printf '\nbind 127.0.0.1 -::1 %s\nprotected-mode yes\nrequirepass %s\n' \
  "$data_ip" "$redis_password" | sudo tee -a /etc/redis/redis.conf >/dev/null

# I allow the web and worker servers to connect to PostgreSQL.
pg_config=$(sudo -u postgres psql -Atqc 'SHOW config_file')
pg_hba=$(sudo -u postgres psql -Atqc 'SHOW hba_file')
printf "listen_addresses = 'localhost,%s'\n" "$data_ip" |
  sudo tee "$(dirname "$pg_config")/conf.d/90-votingapp.conf" >/dev/null
sudo sed -i '/^# BEGIN votingapp$/,/^# END votingapp$/d' "$pg_hba"
printf '\n# BEGIN votingapp\nhost votingapp votingapp %s/32 scram-sha-256\nhost votingapp votingapp %s/32 scram-sha-256\n# END votingapp\n' \
  "$web_ip" "$worker_ip" | sudo tee -a "$pg_hba" >/dev/null

{
  printf '\\set db_password %s\n' "$db_password"
  cat <<'SQL'
SELECT 'CREATE ROLE votingapp LOGIN'
WHERE NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'votingapp') \gexec
ALTER ROLE votingapp PASSWORD :'db_password';
SELECT 'CREATE DATABASE votingapp OWNER votingapp'
WHERE NOT EXISTS (SELECT FROM pg_database WHERE datname = 'votingapp') \gexec
SQL
} | sudo -u postgres psql -v ON_ERROR_STOP=1

pg_cluster_dir=$(dirname "$pg_config")
pg_version=$(basename "$(dirname "$pg_cluster_dir")")
pg_unit="postgresql@$pg_version-$(basename "$pg_cluster_dir").service"
for unit in redis-server.service "$pg_unit"; do
  sudo install -d "/etc/systemd/system/$unit.d"
  printf '[Service]\nRestart=on-failure\n' |
    sudo tee "/etc/systemd/system/$unit.d/override.conf" >/dev/null
done
sudo systemctl daemon-reload
sudo systemctl enable redis-server postgresql
sudo systemctl restart redis-server "$pg_unit"
[[ $(REDISCLI_AUTH="$redis_password" redis-cli -h "$data_ip" ping) == PONG ]]
pg_isready -h "$data_ip"
DATA
}

read_credentials() {
  credentials=$(ssh_private "$data_ip" \
    sudo cat /etc/votingapp/data-secrets)
  redis_password=${credentials%%$'\n'*}
  db_password=${credentials#*$'\n'}
  if ! [[ $redis_password =~ ^[0-9a-f]{64}$ && $db_password =~ ^[0-9a-f]{64}$ ]]; then
    echo "The saved Redis or PostgreSQL password is missing or invalid." >&2
    return 1
  fi
}

deploy_worker() {
  echo "Building and starting the worker on $worker_ip..."
  scp -r "${ssh_options[@]}" "${jump_options[@]}" worker systemd/worker.service "ubuntu@$worker_ip:/home/ubuntu/"
  printf 'DB_HOST=%s\nDB_USERNAME=votingapp\nDB_NAME=votingapp\nDB_PASSWORD=%s\nREDIS_HOST=%s\nREDIS_PASSWORD=%s\n' \
    "$data_ip" "$db_password" "$data_ip" "$redis_password" |
    write_env_file /etc/voting-worker.env ssh_private "$worker_ip"
  ssh_private "$worker_ip" bash -s <<'WORKER'
set -euo pipefail
sudo apt-get update
sudo apt-get install -y dotnet-sdk-10.0
id voting-worker >/dev/null 2>&1 ||
  sudo useradd --system --no-create-home --shell /usr/sbin/nologin voting-worker
dotnet publish "$HOME/worker/Worker.csproj" -c Release -o "$HOME/worker-publish"
sudo install -d -m 0755 /opt/votingapp/worker
sudo cp -R "$HOME/worker-publish/." /opt/votingapp/worker/
sudo install -m 0644 "$HOME/worker.service" /etc/systemd/system/voting-worker.service
sudo systemctl daemon-reload
sudo systemctl enable voting-worker.service
sudo systemctl restart voting-worker.service
# I check logs from this start so an older connection cannot pass the check.
for attempt in {1..20}; do
  invocation=$(systemctl show -p InvocationID --value voting-worker.service)
  if [[ -n $invocation ]] && sudo journalctl "_SYSTEMD_INVOCATION_ID=$invocation" -o cat --no-pager |
      grep -F 'Connected to db' >/dev/null; then
    exit 0
  fi
  sleep 2
done
sudo journalctl -u voting-worker.service -n 25 --no-pager >&2
exit 1
WORKER
}

deploy_web() {
  echo "Installing and starting the voting and results apps on $web_public_ip..."
  # I copy only the app files. The web server installs the dependencies.
  tar -cf - vote/app.py vote/requirements.txt vote/static vote/templates \
    result/server.js result/package.json result/package-lock.json result/views |
    ssh_web 'tar -xf - -C /home/ubuntu'
  scp "${ssh_options[@]}" systemd/vote.service systemd/result.service "ubuntu@$web_public_ip:/home/ubuntu/"
  printf 'REDIS_HOST=%s\nREDIS_PASSWORD=%s\n' "$data_ip" "$redis_password" |
    write_env_file /etc/voting-web.env ssh_web
  printf 'PORT=8080\nPG_HOST=%s\nPG_PORT=5432\nPG_USER=votingapp\nPG_DATABASE=votingapp\nPG_PASSWORD=%s\n' \
    "$data_ip" "$db_password" |
    write_env_file /etc/voting-result.env ssh_web

  ssh_web bash -s <<'WEB'
set -euo pipefail
sudo apt-get update
sudo apt-get install -y python3-venv libatomic1 curl xz-utils
for user in voting-web voting-result; do
  id "$user" >/dev/null 2>&1 ||
    sudo useradd --system --no-create-home --shell /usr/sbin/nologin "$user"
done

node_version=v26.15.0
node_archive="node-$node_version-linux-x64.tar.xz"
node_dir="$HOME/.local/node26"
if [[ ! -x "$node_dir/bin/node" ]] || [[ $("$node_dir/bin/node" --version) != "$node_version" ]]; then
  download_dir=$(mktemp -d)
  trap 'rm -rf "$download_dir"' EXIT
  (
    cd "$download_dir"
    curl -fsSLO "https://nodejs.org/dist/$node_version/$node_archive"
    curl -fsSLO "https://nodejs.org/dist/$node_version/SHASUMS256.txt"
    grep -F "  $node_archive" SHASUMS256.txt | sha256sum --check
    mkdir -p "$node_dir"
    tar -xJf "$node_archive" -C "$node_dir" --strip-components=1
  )
fi
export PATH="$node_dir/bin:$PATH"
(cd "$HOME/result" && npm ci && npm audit --omit=dev --audit-level=high)

sudo install -d -m 0755 /opt/votingapp/vote /opt/votingapp/result /opt/votingapp/bin
sudo cp -R "$HOME"/vote/{app.py,requirements.txt,static,templates} /opt/votingapp/vote/
sudo python3 -m venv /opt/votingapp/vote/.venv
sudo /opt/votingapp/vote/.venv/bin/python -m pip install -r /opt/votingapp/vote/requirements.txt
sudo cp -R "$HOME/result/." /opt/votingapp/result/
sudo install -m 0755 "$node_dir/bin/node" /opt/votingapp/bin/node
sudo install -m 0644 "$HOME/vote.service" /etc/systemd/system/voting-web.service
sudo install -m 0644 "$HOME/result.service" /etc/systemd/system/voting-result.service

sudo systemctl daemon-reload
sudo systemctl enable voting-web.service voting-result.service
sudo systemctl restart voting-web.service voting-result.service
# I give the apps time to start before checking both pages.
for url in http://127.0.0.1/ http://127.0.0.1:8080/; do
  curl -fsS --retry 10 --retry-connrefused --retry-delay 2 --max-time 5 "$url" >/dev/null
done
systemctl is-active voting-web.service voting-result.service
WEB
}

check_ssh
deploy_data
read_credentials
deploy_worker
deploy_web

printf 'Voting page: http://%s/\nResults page: http://%s:8080/\n' "$web_public_ip" "$web_public_ip"
