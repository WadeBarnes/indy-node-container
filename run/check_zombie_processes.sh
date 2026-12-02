#!/usr/bin/env bash

set -u
set -o pipefail

usage() {
    cat <<EOF
Usage: bash $0 [--help]

Report Linux zombie processes, their parents, and Docker container names.
This script is read-only and never restarts containers or sends signals.
Run on the Docker host as the user who owns the Docker daemon/context.
Exit status: 0 for a complete scan (including zombies), 1 for incomplete
diagnostics, or 2 for invalid arguments.
EOF
}

if [[ $# -gt 0 ]]; then
    if [[ $# -eq 1 && ( "$1" == "--help" || "$1" == "-h" ) ]]; then
        usage
        exit 0
    fi
    usage >&2
    exit 2
fi

if [[ "$(uname -s)" != "Linux" || ! -d /proc/self ]]; then
    echo "Error: run this script on the Linux host with /proc mounted." >&2
    exit 1
fi

if ! zombies=$(ps -eo pid=,ppid=,stat=,comm= | awk '$3 ~ /^Z/'); then
    echo "Error: unable to list processes (ps and awk are required)." >&2
    exit 1
fi

if [[ -z "$zombies" ]]; then
    echo "No zombie processes found."
    exit 0
fi

status=0
count=0
while read -r pid ppid state application; do
    count=$((count + 1))
    printf '\nZombie: PID=%s PPID=%s state=%s application=%s\n' \
        "$pid" "$ppid" "$state" "$application"

    if [[ ! -d "/proc/$pid" ]]; then
        echo "  Process disappeared since the scan."
        continue
    fi

    echo "Parent process:"
    if ! ps -p "$ppid" -o pid,ppid,user,stat,comm; then
        echo "  Warning: parent exited or its details could not be read." >&2
        status=1
    fi

    if ! cgroup=$(cat "/proc/$pid/cgroup"); then
        echo "  Warning: cannot read cgroup; process may have exited or access was denied." >&2
        status=1
        continue
    fi

    container_id=
    while IFS= read -r line; do
        if [[ "$line" =~ /docker-([0-9a-f]{64})\.scope(/|$) ||
              "$line" =~ /docker/([0-9a-f]{64})(/|$) ]]; then
            container_id=${BASH_REMATCH[1]}
            break
        fi
    done <<< "$cgroup"

    if [[ -z "$container_id" ]]; then
        echo "Docker container: not identified from cgroup (possibly a host or non-Docker process)."
        printf 'Cgroup:\n%s\n' "$cgroup"
        continue
    fi

    printf 'Docker container ID: %s\n' "$container_id"
    if ! command -v docker >/dev/null 2>&1; then
        echo "  Warning: Docker CLI not found; cannot resolve container name." >&2
        status=1
        continue
    fi

    if container_name=$(docker inspect --type container --format '{{.Name}}' "$container_id"); then
        printf 'Docker container name: %s\n' "${container_name#/}"
    else
        echo "  Warning: cannot resolve container in the current Docker context." >&2
        echo "  For rootless Docker, run as its owner; sudo may select a different daemon." >&2
        status=1
    fi
done <<< "$zombies"

printf '\nZombie processes found in snapshot: %s\n' "$count"
exit "$status"
