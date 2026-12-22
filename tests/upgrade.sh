#!/usr/bin/env bash
# Upgrade test: the old image creates data, the new one has to start with it and still show it.
#
# usage: tests/upgrade.sh OLD_IMAGE NEW_IMAGE
# env:   DOCKER  docker command, may contain arguments (default: docker)
#
# Everything runs inside containers, so the daemon can be a remote one.
set -euo pipefail

old=${1:?usage: tests/upgrade.sh OLD_IMAGE NEW_IMAGE}
new=${2:?usage: tests/upgrade.sh OLD_IMAGE NEW_IMAGE}
read -ra docker <<<"${DOCKER:-docker}"
name=grocyupgrade-$$
c=$name-old
step='read the versions'

d() { "${docker[@]}" "$@" </dev/null; }

finish() {
	local status=$?
	if ((status)); then
		echo "FAIL upgrade: $step"
		d logs --tail 20 "$c" 2>&1 | sed 's/^/  /'
	fi
	d rm -f "$name-old" "$name-new" >/dev/null 2>&1 || true
	d volume rm -f "$name" >/dev/null || true
	exit "$status"
}
trap finish EXIT
trap 'exit 130' INT TERM

# start <old|new> <image>: start the image on the shared volume and log in
start() {
	c=$name-$1
	d run -d --name "$c" --read-only --tmpfs /tmp --user 1234:1234 --no-healthcheck \
		-v "$name:/data" "$2" >/dev/null
	d exec "$c" sh -c '
		for i in $(seq 180); do
			[ "$(curl -s -o /dev/null -w "%{http_code}" http://localhost:8080/login)" = 200 ] && break
			sleep 1
		done
		[ "$(curl -s -o /dev/null -w "%{redirect_url}" -c /tmp/cookies \
			-d username=admin -d password=admin http://localhost:8080/login)" = http://localhost:8080/ ]'
}

# api <path> [json]: GET the path, or POST the JSON to it
api() {
	d exec "$c" curl -sS --fail-with-body -b /tmp/cookies ${2:+-H 'Content-Type: application/json' -d "$2"} \
		"http://localhost:8080/api$1"
}

# create <entity> <json>: prints the id of the new object
create() {
	local reply
	reply=$(api "/objects/$1" "$2")
	[[ $reply =~ \"created_object_id\":\"?([0-9]+) ]]
	echo "${BASH_REMATCH[1]}"
}

version() { d run --rm "$1" php -r 'echo json_decode(file_get_contents("/app/version.json"))->Version;'; }

old_version=$(version "$old")
new_version=$(version "$new")

step="start grocy $old_version"
d run --rm --user 0 -v "$name:/data" "$old" chown 1234:1234 /data
start old "$old"

step='create a product with stock'
location=$(create locations '{"name":"Upgrade shelf"}')
unit=$(create quantity_units '{"name":"Upgrade jar","name_plural":"Upgrade jars"}')
product=$(create products "{\"name\":\"Upgrade jam\",\"location_id\":$location,
	\"qu_id_purchase\":$unit,\"qu_id_stock\":$unit,\"qu_id_consume\":$unit,\"qu_id_price\":$unit}")
api "/stock/products/$product/add" '{"amount":7,"best_before_date":"2999-12-31","price":"1.50"}' >/dev/null
d stop "$c" >/dev/null

step="start grocy $new_version with the same data"
start new "$new"

step='find the product and its stock'
details=$(api "/stock/products/$product")
[[ $details == *'"name":"Upgrade jam"'* ]]
[[ $details =~ \"stock_amount\":\"?7(\.0+)?[\",}] ]]
entries=$(api "/stock/products/$product/entries")
[[ $entries == *'"best_before_date":"2999-12-31"'* ]]

if [[ $old_version != "$new_version" ]]; then
	step="find the backup of grocy $old_version"
	# shellcheck disable=SC2016
	backup=$(d exec "$c" php -r '
		echo (new PDO("sqlite:$argv[1]"))->query("SELECT name FROM products")->fetchColumn();
	' "/data/backups/grocy-$old_version.db")
	[[ $backup == 'Upgrade jam' ]]
fi

echo "ok upgrade from $old_version to $new_version"
