#!/bin/bash -e

# Checks and signs the mpv add-on APKs that katari-release.sh left unsigned in
# buildscripts/release/, and writes the release's ...-SHA256SUMS.txt.
#
# For a release, .github/workflows/katari-release.yml runs this in a job of its own, the only one
# with Katari's key. That key also signs Katari, so this must never run anything from release/,
# and signs nothing but the add-on of the version it is given.
#
# Usage: ./katari-sign.sh [--version <version>] [--release]
#   --version  the version katari-release.sh was given (default: dev)
#   --release  sign with Katari's key, from KATARI_KEYSTORE (a keystore file),
#              KATARI_KEYSTORE_PASSWORD, KATARI_KEY_ALIAS and KATARI_KEY_PASSWORD, which must all
#              be set. Otherwise the Android debug key signs (~/.android/debug.keystore).
# Needs a JDK, python3 and in ANDROID_HOME the build tools of include/depinfo.sh.

# the SHA-256 of the certificate Katari is signed with: the app accepts no add-on with another
katari_cert=636a5b9a15dfeccb011b9bc1d67499922bcef822c57888a36bbfe6a120461472

cd "$( dirname "${BASH_SOURCE[0]}" )"
. ./include/depinfo.sh
. ./include/katari.sh

version=dev
release=
while [ $# -gt 0 ]; do
	case "$1" in
		--version) shift; version=$1 ;;
		--release) release=1 ;;
		*) echo "Unknown argument $1" >&2; exit 1 ;;
	esac
	shift
done
read_release "$version" ${release:+release}

name=libmpv-android-$version
out=$PWD/release
aar=$out/$name.aar
tools=$ANDROID_HOME/build-tools/$v_sdk_build_tools
[ -x "$tools/apksigner" ] || die "The Android build tools $v_sdk_build_tools aren't in ANDROID_HOME ($ANDROID_HOME)"
[ -f "$aar" ] || die "$aar is missing: run katari-release.sh first"

if [ -n "$release" ]; then
	for v in KATARI_KEYSTORE KATARI_KEYSTORE_PASSWORD KATARI_KEY_ALIAS KATARI_KEY_PASSWORD; do
		[ -n "${!v}" ] || die "--release signs with Katari's key, but $v isn't set"
	done
	[ -s "$KATARI_KEYSTORE" ] || die "The keystore $KATARI_KEYSTORE is missing or empty"
else
	export KATARI_KEYSTORE=${ANDROID_USER_HOME:-$HOME/.android}/debug.keystore
	export KATARI_KEYSTORE_PASSWORD=android KATARI_KEY_ALIAS=androiddebugkey KATARI_KEY_PASSWORD=android
	if [ ! -e "$KATARI_KEYSTORE" ]; then
		# what the Android Gradle plugin creates for local builds
		mkdir -p "$(dirname "$KATARI_KEYSTORE")"
		"${JAVA_HOME:+$JAVA_HOME/bin/}keytool" -genkeypair -keystore "$KATARI_KEYSTORE" \
			-storepass android -alias androiddebugkey -keypass android -keyalg RSA -keysize 2048 \
			-validity 10950 -dname 'CN=Android Debug,O=Android,C=US'
	fi
fi

# the entries of a zip file under a directory, without the directory: <zip> <dir>
entries () { unzip -Z1 "$1" "$2/*" | grep -v '/$' | sed "s|^$2/||" | sort; }

check_addon () { # <abi> <apk>
	local a=$1 apk=$2 android=http://schemas.android.com/apk/res/android e
	# the AAR's libraries for its ABI and its assets, byte for byte, and no code
	[ "$(entries "$apk" "lib/$a")" == "$(entries "$aar" "jni/$a")" ] ||
		die "$apk doesn't have the libraries of the AAR's jni/$a/"
	[ "$(unzip -Z1 "$apk" 'lib/*' | grep -v "^lib/$a/")" == "" ] || die "$apk has other ABIs"
	for e in $(entries "$aar" "jni/$a"); do
		cmp -s <(unzip -p "$apk" "lib/$a/$e") <(unzip -p "$aar" "jni/$a/$e") ||
			die "$apk: lib/$a/$e differs from the AAR's"
	done
	[ "$(entries "$apk" assets)" == "$(entries "$aar" assets)" ] || die "$apk lacks the AAR's assets"
	for e in $(entries "$aar" assets); do
		cmp -s <(unzip -p "$apk" "assets/$e") <(unzip -p "$aar" "assets/$e") ||
			die "$apk: assets/$e differs from the AAR's"
	done
	! unzip -Z1 "$apk" | grep -q '\.dex$' || die "$apk has code"
	# the whole manifest, without the notes on the SDK it was compiled with: anything more or
	# other than ../katari-addon declares, such as another package name, isn't the add-on
	"$tools/aapt2" dump xmltree --file AndroidManifest.xml "$apk" |
		sed -E "s/ \(line=[0-9]+\)$//; s/ \(Raw: .*//
			\|^ *A: $android:compileSdkVersion(Codename)?\(0x0101057[23]\)=|d
			/^ *A: platformBuildVersion(Code|Name)=/d" |
		diff -u - <(cat <<-EOF
			N: android=$android
			  E: manifest
			    A: $android:versionCode(0x0101021b)=$version_code
			    A: $android:versionName(0x0101021c)="$version"
			    A: package="app.katari.mpv"
			      E: uses-sdk
			        A: $android:minSdkVersion(0x0101020c)=29
			        A: $android:targetSdkVersion(0x01010270)=36
			      E: application
			        A: $android:label(0x01010001)="Katari mpv add-on"
			        A: $android:hasCode(0x0101000c)=false
			        A: $android:allowBackup(0x01010280)=false
			        A: $android:extractNativeLibs(0x010104ea)=true
			          E: meta-data
			            A: $android:name(0x01010003)="katari.libmpv.version"
			            A: $android:value(0x01010024)="$version"
			          E: meta-data
			            A: $android:name(0x01010003)="katari.libmpv.glue"
			            A: $android:value(0x01010024)=$glue
		EOF
		) || die "$apk doesn't have the add-on's manifest"
}

# signature schemes v2 (as Katari's APKs) and v3; minSdk 29 needs no v1, incremental installs no v4
sign_apk () { # <in> <out>
	"$tools/apksigner" sign --ks "$KATARI_KEYSTORE" --ks-pass env:KATARI_KEYSTORE_PASSWORD \
		--ks-key-alias "$KATARI_KEY_ALIAS" --key-pass env:KATARI_KEY_PASSWORD \
		--min-sdk-version 29 --v1-signing-enabled false --v2-signing-enabled true \
		--v3-signing-enabled true --v4-signing-enabled false --out "$2" "$1"
}

abis=$(unzip -Z1 "$aar" 'jni/*' | awk -F/ 'NF > 2 { print $2 }' | sort -u)
msg "Checking the mpv add-on"
for a in $abis; do check_addon "$a" "$out/katari-mpv-$a-$version-unsigned.apk"; done

msg "Signing the mpv add-on"
for a in $abis; do
	apk=$out/katari-mpv-$a-$version.apk
	sign_apk "${apk%.apk}-unsigned.apk" "$apk"
	rm "${apk%.apk}-unsigned.apk"
	certs=$("$tools/apksigner" verify --print-certs "$apk") || die "$apk's signature doesn't verify"
	echo "$certs"
	[ -z "$release" ] || [ "$(grep '^Signer .* SHA-256 digest: ' <<<"$certs")" == \
		"Signer #1 certificate SHA-256 digest: $katari_cert" ] || die "$apk isn't signed with Katari's key"
	"$tools/zipalign" -c -P 16 4 "$apk" || die "$apk isn't aligned"
done

msg "Writing checksums"
cd "$out"
sha256sum -- "$name"* katari-mpv-*.apk >"$name-SHA256SUMS.txt"
cat "$name-SHA256SUMS.txt"
