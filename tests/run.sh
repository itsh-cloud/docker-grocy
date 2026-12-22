#!/usr/bin/env bash
# Behaviour tests for the image.
#
# usage: tests/run.sh IMAGE [TEST...]
# env:   DOCKER  docker command, may contain arguments (default: docker)
#
# Everything runs inside containers, so the daemon can be a remote one.
set -uo pipefail

image=${1:?usage: tests/run.sh IMAGE [TEST...]}
shift
read -ra docker <<<"${DOCKER:-docker}"
prefix=grocytest-$$

d() { "${docker[@]}" "$@" </dev/null; }

cleanup() {
	local ids
	mapfile -t ids < <(d ps -aq --filter "name=^/?$prefix-")
	((${#ids[@]} == 0)) || d rm -f "${ids[@]}" >/dev/null
	mapfile -t ids < <(d volume ls -q --filter "name=^$prefix-")
	((${#ids[@]} == 0)) || d volume rm "${ids[@]}" >/dev/null
}
trap cleanup EXIT
trap 'exit 130' INT TERM

# Container and volume of a test share the name $prefix-<test>, kept in $c.

# prepare_used <shell script>: fill the volume with the data of an instance that has run before
prepare_used() {
	d run --rm --user 0 -v "$prefix-seed:/seed:ro" -v "$c:/data" "$image" \
		sh -ec "cp -a /seed/. /data
			${1:-}
			chown -R 1234:1234 /data"
}

start() {
	d run -d --name "$c" --read-only --tmpfs /tmp --user 1234:1234 --no-healthcheck \
		--cap-drop ALL --security-opt no-new-privileges -v "$c:/data" "$@" "$image" >/dev/null
}

# wait_for <bash command>: repeat it in the container until it succeeds, for up to 3 minutes
wait_for() {
	d exec "$c" bash -c "
		for _ in {1..180}; do
			$1 && exit
			sleep 1
		done
		exit 1"
}

ready() { wait_for '[ "$(curl -s -o /dev/null -w "%{http_code}" http://localhost:8080/login)" = 200 ]'; }

exit_code() { timeout 60 "${docker[@]}" wait "$c" </dev/null; }

in_volume() { d run --rm --user 1234:1234 -v "$c:/data" "$image" "$@"; }

sql() { in_volume php -r 'echo (new PDO("sqlite:$argv[1]"))->query($argv[2])->fetchColumn();' "$1" "$2"; }

checksum() { in_volume sha256sum "$1"; }

backup_count() { in_volume sh -c 'ls -A /data/backups 2>/dev/null | wc -l'; }

# output_has <text>: whether the last lines of the container's log contain it
output_has() { [[ $(d logs --tail 3 "$c" 2>&1) == *"$1"* ]]; }

# Prints the redirect target and leaves the session in /tmp/cookies.
login_request='curl -s -o /dev/null -w "%{redirect_url}" -c /tmp/cookies \
	-d username=admin -d password=admin http://localhost:8080/login'

fresh_start() {
	start
	# Opening the port without a request shows whether the database was there before any visitor.
	wait_for '(exec 3<>/dev/tcp/127.0.0.1/8080) 2>/dev/null'
	d exec "$c" test -s /data/grocy.db
	[[ $(d exec "$c" curl -s -o /dev/null -w '%{http_code}' http://localhost:8080/login) == 200 ]]
}

login() {
	start
	ready
	[[ $(d exec "$c" sh -c "$login_request") == http://localhost:8080/ ]]
}

sqlite_version() {
	[[ $(d run --rm "$image" php -r 'echo SQLite3::version()["versionString"];') == 3.46.* ]]
}

env_setting() {
	start -e GROCY_CURRENCY=EUR
	ready
	[[ $(d exec "$c" sh -c "$login_request >/dev/null
		curl -s -b /tmp/cookies http://localhost:8080/api/system/config") == *'"CURRENCY":"EUR"'* ]]
}

keeps_config() {
	local before
	in_volume sh -c 'printf "<?php\n// mine\nSetting(\"CURRENCY\", \"CHF\");\n" >/data/config.php'
	before=$(checksum /data/config.php)
	start
	ready
	[[ $(checksum /data/config.php) == "$before" ]]
}

same_version_restart() {
	prepare_used
	start
	ready
	[[ $(backup_count) == 0 ]]
}

# Adds a user called 4711 and makes grocy forget that it ran a migration.
forget_migration='php -r "
	\$db = new PDO(\"sqlite:/data/grocy.db\");
	\$db->exec(\"INSERT INTO users (username, password) VALUES (4711, 4711)\");
	\$db->exec(\"DELETE FROM migrations WHERE migration = MIGRATION\");"'

# Migration 261 can run twice, so this is a real schema migration.
upgrade_backup() {
	prepare_used "echo 4.7.1 >/data/.image-grocy-version; ${forget_migration/MIGRATION/261}"
	start
	ready
	[[ $(sql /data/backups/grocy-4.7.1.db "SELECT COUNT(*) FROM users WHERE username = '4711'") == 1 ]]
	[[ $(sql /data/backups/grocy-4.7.1.db 'SELECT COUNT(*) FROM migrations WHERE migration = 261') == 0 ]]
	[[ $(sql /data/grocy.db 'SELECT COUNT(*) FROM migrations WHERE migration = 261') == 1 ]]
	in_volume sh -c 'grep -qF "\"$(cat /data/.image-grocy-version)\"" /app/version.json'
}

unknown_version_backup() {
	prepare_used 'rm /data/.image-grocy-version'
	start
	ready
	in_volume test -s /data/backups/grocy-unknown.db
}

refuses_downgrade() {
	local before
	prepare_used 'echo 99.0.0 >/data/.image-grocy-version'
	before=$(checksum /data/grocy.db)
	start
	[[ $(exit_code) == 1 ]]
	output_has README
	[[ $(checksum /data/grocy.db) == "$before" ]]
}

# No version has a migration 7000, so this database looks like one from a newer grocy.
refuses_newer_database() {
	local before
	prepare_used
	sql /data/grocy.db 'INSERT INTO migrations (migration) VALUES (7000)'
	before=$(checksum /data/grocy.db)
	start
	[[ $(exit_code) == 1 ]]
	output_has README
	[[ $(checksum /data/grocy.db) == "$before" ]]
	[[ $(backup_count) == 0 ]]
}

invalid_setting_leaves_no_backup() {
	local before
	prepare_used 'echo 4.7.1 >/data/.image-grocy-version'
	before=$(checksum /data/grocy.db)
	start -e GROCY_MODE=nonsense
	[[ $(exit_code) == 1 ]]
	output_has settings
	[[ $(checksum /data/grocy.db) == "$before" ]]
	[[ $(backup_count) == 0 ]]
	in_volume test ! -e /data/.image-grocy-upgrade
}

keeps_existing_backup() {
	prepare_used 'echo 4.7.1 >/data/.image-grocy-version
		mkdir -p /data/backups; echo precious >/data/backups/grocy-4.7.1.db'
	start
	ready
	[[ $(in_volume cat /data/backups/grocy-4.7.1.db) == precious ]]
	[[ $(backup_count) == 2 ]]
}

backup_failure_stops() {
	local before
	prepare_used 'echo 4.7.1 >/data/.image-grocy-version; rm -rf /data/backups; touch /data/backups'
	before=$(checksum /data/grocy.db)
	start
	[[ $(exit_code) == 1 ]]
	[[ $(in_volume cat /data/.image-grocy-version) == 4.7.1 ]]
	[[ $(checksum /data/grocy.db) == "$before" ]]
}

full_disk_stops() {
	local output
	# The database fits into 1 MB, a copy of it does not.
	output=$(d run --rm --read-only --tmpfs /tmp --tmpfs /data:size=1m,mode=777 --user 1234:1234 \
		-v "$prefix-seed:/seed:ro" "$image" sh -c '
		cp /seed/grocy.db /data/ && echo 4.7.1 >/data/.image-grocy-version || exit
		timeout 60 start-grocy 2>&1
		echo "exit code $?, version $(cat /data/.image-grocy-version), backups $(ls -A /data/backups | wc -l)"
		cmp /seed/grocy.db /data/grocy.db && echo unchanged')
	[[ $output == *"disk is full"* ]]
	[[ $output == *"the backup failed"* ]]
	[[ $output == *"exit code 1, version 4.7.1, backups 0"*unchanged ]]
}

# Migration 262 cannot run twice, so the tests below fail after the backup on every start.

failing_migration_saves_one_backup() {
	local before
	prepare_used "echo 4.7.1 >/data/.image-grocy-version; ${forget_migration/MIGRATION/262}"
	start
	[[ $(exit_code) == 1 ]]
	before=$(checksum /data/backups/grocy-4.7.1.db)
	for _ in 1 2; do
		d start "$c" >/dev/null
		[[ $(exit_code) == 1 ]]
	done
	output_has /data/backups/grocy-4.7.1.db
	[[ $(in_volume cat /data/.image-grocy-version) == 4.7.1 ]]
	[[ $(checksum /data/backups/grocy-4.7.1.db) == "$before" ]]
	[[ $(backup_count) == 1 ]]
}

# An upgrade fails halfway, an older image gets the database, then an upgrade is tried again.
rollback_keeps_first_backup() {
	local backup database
	prepare_used "echo 4.7.1 >/data/.image-grocy-version; ${forget_migration/MIGRATION/262}"
	start
	[[ $(exit_code) == 1 ]]
	backup=$(checksum /data/backups/grocy-4.7.1.db)

	# Migration 7000 turns this image into the older one.
	sql /data/grocy.db 'INSERT INTO migrations (migration) VALUES (7000)'
	database=$(checksum /data/grocy.db)
	d start "$c" >/dev/null
	[[ $(exit_code) == 1 ]]
	output_has README
	[[ $(checksum /data/grocy.db) == "$database" ]]
	in_volume test -e /data/.image-grocy-upgrade

	# An older image that does start removes the file of the unfinished upgrade.
	sql /data/grocy.db 'DELETE FROM migrations WHERE migration = 7000'
	in_volume rm /data/.image-grocy-upgrade
	d start "$c" >/dev/null
	[[ $(exit_code) == 1 ]]
	[[ $(checksum /data/backups/grocy-4.7.1.db) == "$backup" ]]
	[[ $(backup_count) == 2 ]]
}

changed_database_gets_new_backup() {
	local second
	prepare_used "rm /data/.image-grocy-version; ${forget_migration/MIGRATION/262}"
	start
	[[ $(exit_code) == 1 ]]
	in_volume test -s /data/backups/grocy-unknown.db
	in_volume test -s /data/.image-grocy-upgrade
	sql /data/grocy.db 'INSERT INTO users (username, password) VALUES (4712, 4712)'
	d start "$c" >/dev/null
	[[ $(exit_code) == 1 ]]
	second=$(in_volume sh -c 'ls /data/backups/grocy-unknown-*.db')
	[[ $(sql "$second" "SELECT COUNT(*) FROM users WHERE username = '4712'") == 1 ]]
}

unwritable_data() {
	local output
	# Docker resets the owner of an empty volume to that of the image, hence the file.
	d run --rm --user 0 -v "$c:/data" "$image" \
		sh -ec 'touch /data/file; chown root:root /data; chmod 755 /data'
	start
	[[ $(exit_code) == 1 ]]
	output=$(d logs "$c" 2>&1)
	[[ $output == */data* && $output == *"uid 1234"* ]]
}

large_upload() {
	start
	ready
	# The file name is base64 for photo.jpg.
	[[ $(d exec "$c" sh -c "$login_request >/dev/null
		head -c 10485760 /dev/urandom >/tmp/photo.jpg
		curl -s -o /dev/null -w '%{http_code}' -b /tmp/cookies -T /tmp/photo.jpg \
			-H 'Content-Type: application/octet-stream' \
			http://localhost:8080/api/files/productpictures/cGhvdG8uanBn
		cmp /tmp/photo.jpg /data/storage/productpictures/photo.jpg") == 204 ]]
}

data_not_served() {
	local path
	start
	ready
	for path in /data/grocy.db /../data/config.php; do
		[[ $(d exec "$c" curl -s --path-as-is -o /dev/null -w '%{http_code}' "http://localhost:8080$path") == 40[04] ]]
	done
}

xml_refused() {
	start
	ready
	[[ $(d exec "$c" curl -s -o /dev/null -w '%{http_code}' -H 'Content-Type: text/xml' \
		-d '<a/>' http://localhost:8080/login) == 403 ]]
}

health_check() {
	in_volume sh -c 'printf "<?php\nSetting(\"BASE_PATH\", \"/grocy\");\n" >/data/config.php'
	start
	wait_for 'curl -s -o /dev/null http://localhost:8080/'
	d exec "$c" check-grocy
	# Without a server the same command has to fail.
	[[ $(d run --rm "$image" sh -c 'check-grocy || echo unhealthy') == unhealthy ]]
}

code_not_writable() {
	[[ $(d run --rm --user 1234:1234 "$image" sh -c '
		test -f /app/version.json && find /app -writable | wc -l') == 0 ]]
}

# Docker kills the container after 9 seconds, which shows as exit code 137.
stops_quickly() {
	start
	ready
	d stop -t 9 "$c" >/dev/null
	[[ $(d inspect -f '{{.State.ExitCode}}' "$c") == 0 ]]
}

# Never call this in a condition, that would switch off set -e in the test.
run() {
	(
		c=$prefix-$1
		set -eE
		trap 'echo "  failed: $BASH_COMMAND (lines $LINENO ${BASH_LINENO[*]})" >&2' ERR
		"$1"
	)
	(($? == 0)) && return
	d logs --tail 20 "$prefix-$1" 2>&1 | sed 's/^/  /'
	return 1
}

all=(fresh_start login sqlite_version env_setting keeps_config same_version_restart upgrade_backup
	unknown_version_backup refuses_downgrade refuses_newer_database invalid_setting_leaves_no_backup
	keeps_existing_backup backup_failure_stops full_disk_stops failing_migration_saves_one_backup
	rollback_keeps_first_backup changed_database_gets_new_backup unwritable_data large_upload
	data_not_served xml_refused health_check code_not_writable stops_quickly)
(($#)) || set -- "${all[@]}"

seed() {
	start
	ready
	d stop "$c" >/dev/null
}
run seed
failed=$?
((failed == 0)) || echo "FAIL seed: the tests that need existing data cannot pass"

for name; do
	run "$name"
	if (($? == 0)); then
		echo "ok $name"
	else
		echo "FAIL $name"
		failed=1
	fi
done
exit "$failed"
