#!/usr/bin/bash

DISK_COUNT=0

source /etc/sysconfig/disks.sh

declare -i FOUND=$(find /dev -maxdepth 1 -type b -name 'sd*' | wc -l)

if [[ "$FOUND" -ne "$DISK_COUNT" ]]; then
	echo "physical disk count ${FOUND} not same with setting ${DISK_COUNT}" >&2

	declare -i N=5
	while [[ $N -gt 0 ]]; do
		beep -D 120 -f 2400 -l 100 -n -f 2000 -l 100
		N=$((N - 1))
		sleep 0.3
	done

	exit 1
else
	echo "physical disk count ${FOUND} same with setting" >&2
	beep -D 60 -f 2200 -l 150 -n -f 2600 -l 150

	exit 0
fi
