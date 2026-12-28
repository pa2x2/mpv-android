#!/bin/bash

# What katari-release.sh, which builds a release, and katari-sign.sh, which signs it, share.
# Sourced from buildscripts/.

msg () { printf '\e[1;34m==> %s\e[m\n' "$1"; }
die () { printf '\e[1;31m%s\e[m\n' "$1" >&2; exit 1; }

# The add-on's versionCode. A release version is YYYY-MM-DD-N, the date of the release and a
# counter N from 1 to 99 without leading zeros, and gets YYYYMMDD * 100 + N: 2026-10-23-2 is
# 2026102302. So the codes go up as long as no release is tagged with an earlier date than the
# last one; katari-release.sh --release checks that against the tags already pushed. Other
# versions are for local builds only: YYYY-MM-DD-<anything else> (e.g. 2026-10-23-test) gets
# YYYYMMDD * 100, below that day's releases, and dev gets 1. Anything else fails.
version_code () { # <version> [release]
	local v=$1
	if [[ "$v" =~ ^(20[0-9]{2})-([0-9]{2})-([0-9]{2})-(.+)$ ]]; then
		local date=${BASH_REMATCH[1]}${BASH_REMATCH[2]}${BASH_REMATCH[3]} n=${BASH_REMATCH[4]}
		python3 -c 'import datetime, sys; datetime.date.fromisoformat(sys.argv[1])' \
			"${v:0:10}" 2>/dev/null || return 1
		if [[ "$n" =~ ^[1-9][0-9]?$ ]]; then
			echo $(( 10#$date * 100 + n ))
		elif [ -z "$2" ]; then
			echo $(( 10#$date * 100 ))
		else
			return 1
		fi
	elif [[ "$v" == dev && -z "$2" ]]; then
		echo 1
	else
		return 1
	fi
}

# Sets version_code and glue, the JNI glue level the AAR's MPVLib declares; katari-glue.py checks
# that one against classes.jar.
read_release () { # <version> [release]
	[[ "$1" =~ ^[0-9A-Za-z][0-9A-Za-z._-]*$ ]] || die "Invalid version '$1'"
	version_code=$(version_code "$@") || die \
		"The version '$1' has no add-on versionCode: releases are YYYY-MM-DD-N, N from 1 to 99"
	glue=$(sed -n 's/^ *const val GLUE_LEVEL: Int = \([1-9][0-9]*\)$/\1/p' \
		../libmpv/src/main/java/is/xyz/mpv/MPVLib.kt)
	[[ "$glue" =~ ^[1-9][0-9]*$ ]] || die "Can't read GLUE_LEVEL from MPVLib.kt"
}
