#!/bin/bash
# Measures Lovablood with a real model, apart from any Lovablood that is already on this computer.
# Everything it makes is in the folder ~/lovablood-measure and in Docker under the name "lovablood-measure".
# It never touches the container, image or volume called "lovablood", nor port 4600.
#   bash measure-isolated.sh up         make the checkout, the image and the container (10 to 20 minutes, no model)
#   bash measure-isolated.sh signin     sign in to Claude Code inside that container. For a person, in a terminal
#   bash measure-isolated.sh baseline   the two apps with Claude Code, at most 2,800,000 tokens
#   bash measure-isolated.sh others     the same two apps with OpenAI, Gemini and OpenRouter, at most $3.70, $2.70 and $2.70.
#                                       Only after a baseline in which both apps work, and only those that have a key there
#   bash measure-isolated.sh status     what is running, and who can answer
#   bash measure-isolated.sh down       keep the reports in ~/lovablood-measure-reports, remove all the rest
set -euo pipefail
NAME=lovablood-measure
PORT=4700
COMMIT=c45cf96bd5c244a0aafb4e4ac6c57bcea96456fe
DIR=$HOME/$NAME
KEEP=$HOME/$NAME-reports
REPO=$DIR/repo
MINE=$DIR/made-by-measure-isolated
PATH=$PATH:/usr/local/bin:/opt/homebrew/bin:/Applications/Docker.app/Contents/Resources/bin
export NODE_PATH=$DIR/tools/node_modules PLAYWRIGHT_BROWSERS_PATH=$DIR/browsers LOVABLOOD_PORT=$PORT

die() { echo "$*" >&2; exit 1; }
need() {
  command -v docker >/dev/null || die "Docker isn't installed."
  docker info >/dev/null 2>&1 || die "Docker isn't running. Open Docker Desktop first."
}
home() { curl -fs "http://localhost:$PORT/api/home"; }

up() {
  need
  command -v git >/dev/null || die "git isn't installed."
  [ "$(node -p 'process.versions.node.split(".")[0]' 2>/dev/null || echo 0)" -ge 22 ] || die "Node 22 or newer is needed."
  [ ! -e "$DIR" ] || die "$DIR is there already. Look at it, or remove it with: $0 down"
  [ -z "$(docker ps -aq -f "name=^$NAME\$")" ] || die "There is a container $NAME already."
  ! docker volume inspect "$NAME" >/dev/null 2>&1 || die "There is a volume $NAME already."
  ! curl -s -o /dev/null "http://localhost:$PORT/" || die "Something else uses port $PORT."
  mkdir "$DIR" && touch "$MINE"
  git clone -q https://github.com/adirbenyossef/lovablood "$REPO"
  git -C "$REPO" checkout -q "$COMMIT"
  echo "$COMMIT" >"$REPO/COMMIT"
  # The independent checks and their example apps stay outside of the image, so nothing in there can read or change them.
  cp "$REPO/Dockerfile" "$DIR/Dockerfile"
  { cat "$REPO/.dockerignore"; printf '%s\n' tests scripts/acceptance.mjs scripts/measure.mjs scripts/report.mjs scripts/measured docs/measure.md docs/measurements; } >"$DIR/Dockerfile.dockerignore"
  docker build -t "$NAME" -f "$DIR/Dockerfile" "$REPO"
  npm install --prefix "$DIR/tools" --no-save --ignore-scripts playwright@1.63.0
  "$DIR/tools/node_modules/.bin/playwright" install chromium
  # No key, no folder and no sign-in of this computer goes in. Only this computer reaches the port.
  # Inside it uses the same port, because Lovablood refuses requests that name another one.
  # The two options are the ones Lovablood always needs: with them bubblewrap can make its sandbox for app code.
  docker run -d --init --name "$NAME" --memory 6g --pids-limit 2048 \
    --security-opt seccomp=unconfined --security-opt systempaths=unconfined \
    -p "127.0.0.1:$PORT:$PORT" -e "LOVABLOOD_PORT=$PORT" -v "$NAME:/home/lovablood" "$NAME" /opt/lovablood/dist/lovablood "$PORT" >/dev/null
  for _ in $(seq 60); do home >/dev/null && { echo "Ready at http://localhost:$PORT"; return; }; sleep 0.5; done
  die "It didn't start. See: docker logs $NAME"
}

status() {
  need
  docker ps -a -f "name=^$NAME\$" --format '{{.Names}}  {{.Status}}'
  echo "Claude Code: $(docker exec "$NAME" claude --version)"
  docker exec "$NAME" claude auth status 2>/dev/null | grep -E '"(loggedIn|authMethod|apiProvider|subscriptionType)"' || true
  home | node -e 'let t="";process.stdin.on("data",d=>t+=d).on("end",()=>{const h=JSON.parse(t);console.log("Lovablood",h.version,h.commit,"Blood",h.blood,h.problem||"");for(const s of h.sources)console.log(" ",s.id,s.ready?"ready":"not ready",s.address)})'
}

baseline() {
  need
  # One run only: a second one would need its own part of the budget.
  ! ls "$REPO"/docs/measurements/*claude-code*.md >/dev/null 2>&1 || die "The baseline ran already. Its report is in $REPO/docs/measurements."
  docker exec "$NAME" claude auth status 2>/dev/null | grep -q '"loggedIn": *true' || die "Claude Code isn't signed in there yet: bash $0 signin"
  version=$(docker exec "$NAME" claude --version)
  cd "$REPO"
  [ -z "$(git status --porcelain)" ] || die "The checkout was changed. Nothing was started."
  node scripts/measure.mjs claude-code claude-opus-5-6 --only tip-calculator,reading-diary --budget 2800000 \
    --prices docs/measurements/prices.json --note "Isolated container in Docker, Claude Code $version" --yes
}

others() {
  need
  cd "$REPO"
  node -e '
    const fs = require("fs"), d = "docs/measurements/", f = fs.readdirSync(d).filter(x => /^20.*claude-code.*\.json$/.test(x))
    const rows = f.length === 1 ? JSON.parse(fs.readFileSync(d + f[0])).rows : []
    process.exit(rows.length === 2 && rows.every(r => r.check.result === "works") ? 0 : 1)' || die "There is no baseline in which both apps work, so nothing was started."
  for one in "openai gpt-6.2-sol 3.70" "gemini gemini-4-hydrogen 2.70" "openrouter z-ai/glm-5.4 2.70"; do
    set -- $one
    if ls docs/measurements/20*-"$1"-* >/dev/null 2>&1; then echo "$1 ran already."; continue; fi
    home | grep -qE "\"id\":\"$1\"[^}]*\"ready\":true" || { echo "$1 has no key there, so it is left out."; continue; }
    node scripts/measure.mjs "$1" "$2" --only tip-calculator,reading-diary --budget-dollars "$3" \
      --prices docs/measurements/prices.json --note "Isolated container in Docker" --yes || echo "$1 ended early. See its report."
  done
}

down() {
  need
  [ -e "$MINE" ] || die "$DIR wasn't made by this script, so nothing was removed."
  if ls "$REPO"/docs/measurements/20*-* >/dev/null 2>&1; then mkdir -p "$KEEP" && cp "$REPO"/docs/measurements/20*-* "$KEEP/" && echo "The reports are in $KEEP"; fi
  docker exec "$NAME" claude auth logout >/dev/null 2>&1 || true
  docker rm -f "$NAME" >/dev/null 2>&1 || true
  docker volume rm "$NAME" >/dev/null 2>&1 || true
  docker image rm "$NAME" >/dev/null 2>&1 || true
  rm -rf "$DIR"
  echo "Removed the container, volume and image $NAME, and $DIR. Docker's build cache stays; it has no sign-in in it."
}

case "${1:-}" in
  up) up ;;
  signin) need; docker exec -it "$NAME" claude auth login ;;
  baseline) baseline ;;
  others) others ;;
  status) status ;;
  down) down ;;
  *) sed -n '2,12p' "$0"; exit 2 ;;
esac
