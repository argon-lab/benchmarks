#!/usr/bin/env bash
# Undo one applied merge after other writes have landed on the same branch,
# run with a published release of Argon.
#
#   scripts/merge_undo_walkthrough_docker.sh <argonctl version> <new output directory>
#
# MongoDB 7.0.48 runs as a one-member replica set without access control. The
# CLI runs in a node container installed from npm. Both share one network
# namespace; nothing is published on the host. main is checked out and
# captured the whole time, as it is when an application writes to it.
set -euo pipefail
VERSION="${1:?argonctl version, for example 2.13.2}"
OUT="${2:?new output directory}"
[ ! -e "$OUT" ] || { echo "output directory already exists: $OUT" >&2; exit 1; }
mkdir -p "$OUT"
OUT="$(cd "$OUT" && pwd)"
MONGO_IMAGE='mongo:7.0.48@sha256:41e8195b2791692695e1dc9bd21cd51d0a3af05fff8ace9304a5c1acf94f1ae1'
DB=argonundo-mongo
CLI=argonundo-cli
ENGINE='mongodb://localhost:27017/?replicaSet=rs0'
cleanup() { docker rm -fv "$CLI" "$DB" >/dev/null 2>&1 || true; }
trap cleanup EXIT

T="$OUT/transcript.txt"
: > "$T"
# The CLI logs "WAL Monitor: Started/Stopped health monitoring" on stderr around
# every command; those two lines are left out of the transcript.
clean() { grep -v "WAL Monitor: " || true; }
say() { printf '\n## %s\n' "$*" | tee -a "$T"; }
show() { printf '\n$ %s\n' "$*" | tee -a "$T"; }
note() { printf '%s\n' "$*" | tee -a "$T"; }
run() { # run <container> <shown command> <command...>: record a command and its output
  local where=$1 shown=$2; shift 2
  show "$shown"
  docker exec "$where" "$@" 2>&1 | clean | tee -a "$T" || true
}
field() { python3 -c 'import json,sys; t=sys.stdin.read(); print(json.loads(t[:t.rindex("}")+1])[sys.argv[1]])' "$1"; }
sandbox() { # sandbox <name>: create it with capture running, print its connection string
  docker exec -d "$CLI" bash -c "argon sandbox create -p shop --name $1 --ttl 2h --watch --actor $1 --output json > /tmp/$1.log 2>&1"
  for _ in $(seq 1 60); do docker exec "$CLI" grep -q "Capturing writes" "/tmp/$1.log" 2>/dev/null && break; sleep 1; done
  docker exec "$CLI" cat "/tmp/$1.log" | clean | field connection_string
}
preview() { # preview <branch>: record a merge preview, set PLAN
  show "argon merge preview -p shop -b $1"
  local reply
  reply="$(docker exec "$CLI" argon merge preview -p shop -b "$1" 2>&1 | clean)"
  printf '%s\n' "$reply" | tee -a "$T"
  PLAN="$(printf '%s' "$reply" | grep -oE 'Plan [0-9a-f]{24} saved' | awk '{print $2}')"
}
PRICES='db.products.find({_id: {$in: IDS}}).sort({_id: 1}).toArray().map(d => d._id + "  price " + d.price + "  stock " + d.stock)'
prices() { # prices <shown variable> <uri> <ids as a JS array>
  run "$DB" "mongosh \"\$$1\" --eval '${PRICES//IDS/$3}'" mongosh --quiet "$2" --eval "${PRICES//IDS/$3}"
}

docker run -d --name "$DB" "$MONGO_IMAGE" mongod --replSet rs0 --bind_ip_all >/dev/null
for _ in $(seq 1 60); do docker exec "$DB" mongosh --quiet --eval 'db.adminCommand({ping:1})' >/dev/null 2>&1 && break; sleep 1; done
docker exec "$DB" mongosh --quiet --eval 'rs.initiate({_id:"rs0",members:[{_id:0,host:"localhost:27017"}]})' >/dev/null
for _ in $(seq 1 60); do docker exec "$DB" mongosh --quiet --eval 'if (!db.hello().isWritablePrimary) quit(1)' >/dev/null 2>&1 && break; sleep 1; done
docker exec "$DB" mongosh --quiet "$ENGINE" --eval '
  const shop = db.getSiblingDB("shop");
  const id = i => "p-" + String(i).padStart(3, "0");
  shop.products.insertMany(Array.from({length: 200}, (_, i) => ({_id: id(i), category: ["audio", "video", "cables", "power"][i % 4], price: 2000 + i * 100, stock: 50})));
  shop.products.createIndex({category: 1});' >/dev/null

docker run -d --name "$CLI" --network "container:$DB" -e MONGODB_URI="$ENGINE" node:24-bookworm sleep infinity >/dev/null
docker exec "$CLI" npm install -g "argonctl@$VERSION" --allow-scripts=argonctl >/dev/null 2>&1

{
  echo "# Undo one merge after other writes have landed"
  echo "argonctl@$VERSION from npm: $(docker exec "$CLI" argon --version 2>/dev/null)"
  echo "argon-bin sha256: $(docker exec "$CLI" bash -c 'sha256sum "$(npm root -g)"/argonctl/bin/argon-bin 2>/dev/null | cut -d" " -f1')"
  echo "MongoDB $(docker exec "$DB" mongosh --quiet "$ENGINE" --eval 'db.version()') ($MONGO_IMAGE), one-member replica set, no access control"
  echo "Prices are in cents. shop.products has 200 documents, p-000 to p-199; every fourth one is in category audio."
  echo "Started $(date -u +%FT%TZ)"
} | tee -a "$T"

say "Import the database and check out main, with capture running"
run "$CLI" 'argon import database --uri "$ENGINE" --database shop --project shop --source-quiesced --yes' \
  argon import database --uri "$ENGINE" --database shop --project shop --source-quiesced --yes
MAIN="$(docker exec "$CLI" argon checkout -p shop -b main --output json 2>/dev/null | field connection_string)"
docker exec -d "$CLI" bash -c 'argon watch -p shop -b main > /tmp/watch-main.log 2>&1'
for _ in $(seq 1 60); do docker exec "$CLI" grep -q "Watching for changes" /tmp/watch-main.log 2>/dev/null && break; sleep 1; done
show 'argon checkout -p shop -b main'
show 'argon watch -p shop -b main &   # capture what the application writes to main'
note "(\$MAIN below is main's connection string, ${MAIN//localhost:27017/…}.)"

say "The pricing agent's sandbox"
show 'argon sandbox create -p shop --name pricing-agent --ttl 2h --watch --actor pricing-agent &'
PRICING="$(sandbox pricing-agent)"
note "(\$PRICING below is the sandbox's connection string.)"
note "The task was: take 5.00 off the audio products below p-020, add the promo product, retire p-199."
note "The agent set the price to 500 instead of subtracting 500."
run "$DB" 'mongosh "$PRICING" --eval '\''db.products.updateMany({category: "audio", _id: {$lt: "p-020"}}, {$set: {price: 500}}).modifiedCount'\''' \
  mongosh --quiet "$PRICING" --eval 'db.products.updateMany({category: "audio", _id: {$lt: "p-020"}}, {$set: {price: 500}}).modifiedCount'
run "$DB" 'mongosh "$PRICING" --eval '\''db.products.insertOne({_id: "p-900", category: "audio", price: 0, stock: 0}); db.products.deleteOne({_id: "p-199"}).deletedCount'\''' \
  mongosh --quiet "$PRICING" --eval 'db.products.insertOne({_id: "p-900", category: "audio", price: 0, stock: 0}); db.products.deleteOne({_id: "p-199"}).deletedCount'
sleep 4

say "The merge that should not have been approved"
preview pricing-agent
BAD="$PLAN"
run "$CLI" "argon merge apply $BAD" argon merge apply "$BAD"
sleep 4
prices MAIN "$MAIN" '["p-000", "p-004", "p-199", "p-900"]'

say "main keeps moving: an order, then another agent's merge"
run "$DB" 'mongosh "$MAIN" --eval '\''db.products.updateOne({_id: "p-004"}, {$inc: {stock: -1}}); db.products.updateOne({_id: "p-150"}, {$inc: {stock: -2}}); db.orders.insertOne({_id: "o-1001", items: ["p-004", "p-150", "p-150"]}).insertedId'\''' \
  mongosh --quiet "$MAIN" --eval 'db.products.updateOne({_id: "p-004"}, {$inc: {stock: -1}}); db.products.updateOne({_id: "p-150"}, {$inc: {stock: -2}}); db.orders.insertOne({_id: "o-1001", items: ["p-004", "p-150", "p-150"]}).insertedId'
sleep 4
show 'argon sandbox create -p shop --name inventory-agent --ttl 2h --watch --actor inventory-agent &'
INVENTORY="$(sandbox inventory-agent)"
run "$DB" 'mongosh "$INVENTORY" --eval '\''db.products.updateMany({_id: {$gte: "p-100", $lt: "p-105"}}, {$inc: {stock: 100}}).modifiedCount'\''' \
  mongosh --quiet "$INVENTORY" --eval 'db.products.updateMany({_id: {$gte: "p-100", $lt: "p-105"}}, {$inc: {stock: 100}}).modifiedCount'
sleep 4
preview inventory-agent
run "$CLI" "argon merge apply $PLAN" argon merge apply "$PLAN"
sleep 4
run "$CLI" 'argon merge list -p shop' argon merge list -p shop
show "argon merge list -p shop -o json | jq '.plans[] | {id, source_branch, status, merge_from_lsn, merge_lsn, merge_changes}'"
LIST="$(docker exec "$CLI" argon merge list -p shop -o json 2>/dev/null)"
printf '%s' "$LIST" | python3 -c '
import json, sys
for p in json.load(sys.stdin)["plans"]:
    print(json.dumps({k: p.get(k) for k in ("id", "source_branch", "status", "merge_from_lsn", "merge_lsn", "merge_changes")}, indent=2))' | tee -a "$T"
FROM="$(printf '%s' "$LIST" | python3 -c 'import json,sys; print(next(p["merge_from_lsn"] for p in json.load(sys.stdin)["plans"] if p["id"] == sys.argv[1]))' "$BAD")"

say "Undo by LSN range would take the later writes with it"
run "$CLI" "argon undo -p shop -b main --from-lsn $FROM --dry-run" argon undo -p shop -b main --from-lsn "$FROM" --dry-run

say "Undo the one merge"
run "$CLI" "argon undo --merge $BAD --dry-run" argon undo --merge "$BAD" --dry-run
run "$CLI" "argon undo --merge $BAD" argon undo --merge "$BAD"
sleep 4
prices MAIN "$MAIN" '["p-000", "p-004", "p-016", "p-100", "p-150", "p-199", "p-900"]'
run "$DB" 'mongosh "$MAIN" --eval '\''db.orders.countDocuments()'\''' mongosh --quiet "$MAIN" --eval 'db.orders.countDocuments()'

say "The skipped document is fixed by hand"
run "$DB" 'mongosh "$MAIN" --eval '\''db.products.updateOne({_id: "p-004"}, {$set: {price: 2400}}).modifiedCount'\''' \
  mongosh --quiet "$MAIN" --eval 'db.products.updateOne({_id: "p-004"}, {$set: {price: 2400}}).modifiedCount'
sleep 4
prices MAIN "$MAIN" '["p-004"]'

say "Running the same undo again changes nothing"
run "$CLI" "argon undo --merge $BAD" argon undo --merge "$BAD"

say "What a new sandbox reads, and what the first sandbox would merge now"
show 'argon sandbox create -p shop --name next-run --ttl 2h --output json | jq -r .connection_string'
NEXT="$(docker exec "$CLI" argon sandbox create -p shop --name next-run --ttl 2h --output json 2>/dev/null | field connection_string)"
note "(\$NEXT below is that connection string.)"
prices NEXT "$NEXT" '["p-000", "p-004", "p-100", "p-199", "p-900"]'
preview pricing-agent

echo | tee -a "$T"
echo "Finished $(date -u +%FT%TZ)" | tee -a "$T"
docker exec "$CLI" cat /tmp/watch-main.log > "$OUT/watch-main.log" 2>&1 || true
docker logs "$DB" > "$OUT/mongod.log" 2>&1 || true
gzip -9 "$OUT/mongod.log"
echo "wrote $T"
