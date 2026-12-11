#!/bin/sh

# Checks that the default Mission Portal Apache cipher list in controls/def.cf
# (def.cfe_enterprise_mission_portal_apache_sslciphersuite) still matches the
# Mozilla intermediate profile, see https://ssl-config.mozilla.org/
#
# With --update, rewrites the list in controls/def.cf to match instead and
# prints the Mozilla guidelines version (used by .github/workflows/sync_mozilla_ciphers.yml).

case "$1" in
    "" | --update) ;;
    *) echo "Usage: $0 [--update]" 1>&2; exit 2 ;;
esac

cd "$(dirname "$0")/.." || exit 1
def=controls/def.cf
url="https://ssl-config.mozilla.org/guidelines/latest.json"

fail() {
    echo "FAIL: $*" 1>&2
    exit 1
}

guidelines=$(curl -fsSL --retry 3 --max-time 30 "$url") || fail "could not fetch $url"
version=$(printf '%s' "$guidelines" | jq -r '((.href // "") | capture("(?<v>[0-9.]+)\\.json$").v) // (.version | tostring)')
expected=$(printf '%s' "$guidelines" | jq -r '.configurations.intermediate.ciphers.openssl | join(":")')

# Both end up in policy or the pull request, so only accept plain values
printf '%s' "$version" | grep -Eqx '[0-9][0-9.]*' || fail "unexpected guidelines version '$version' in $url"
printf '%s' "$expected" | grep -Eqx '[A-Za-z0-9-]+(:[A-Za-z0-9-]+)*' || fail "unexpected cipher list '$expected' in $url"

# Prints the cipher list in $def, or with an argument, prints $def with the list
# replaced by it. Fails unless the promise has exactly one string => "..." value.
ciphers() {
    awk -v new="$1" '
        /"cfe_enterprise_mission_portal_apache_sslciphersuite"/ { found = 1 }
        found && /string => "[^"]*"/ {
            found = 0
            replaced++
            if (new == "") { sub(/.*string => "/, ""); sub(/".*/, ""); print; exit }
            sub(/string => "[^"]*"/, "string => \"" new "\"")
        }
        found && /;/ { found = 0 }
        new != "" { print }
        END { exit replaced == 1 ? 0 : 1 }' "$def"
}

actual=$(ciphers) || fail "could not find the cipher list in $def"

if [ "$actual" = "$expected" ]
then
    echo "PASS: $def cipher list matches Mozilla intermediate guidelines $version" 1>&2
elif [ "$1" = "--update" ]
then
    tmp=$(mktemp) || exit 1
    if ciphers "$expected" > "$tmp"
    then
        cat "$tmp" > "$def"
    fi
    rm -f "$tmp"
    [ "$(ciphers)" = "$expected" ] || fail "could not update the cipher list in $def"
    echo "UPDATED: $def cipher list to Mozilla intermediate guidelines $version" 1>&2
else
    echo "FAIL: $def cipher list does not match Mozilla intermediate guidelines $version" 1>&2
    echo "  $def:  $actual" 1>&2
    echo "  Mozilla: $expected" 1>&2
    echo "  Run: sh tests/sync_mozilla_ciphers.sh --update" 1>&2
    exit 1
fi

if [ "$1" = "--update" ]
then
    echo "$version"
fi
exit 0
