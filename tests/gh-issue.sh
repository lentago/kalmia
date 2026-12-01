#!/bin/bash
# ============================================================================
# gh-issue — tests the gh-issue helper (roles/shell/templates/gh-issue.j2,
# kalmia#407) against a stub gh: the plain form files exactly as before, and
# --type / GH_ISSUE_TYPE check the name first, then file and type in two calls.
# The template carries no Jinja, so it runs as it is (through bash: a template
# is not executable in the repo).
#
#   tests/gh-issue.sh
# Needs bash. Exit 0 when clean. Nothing here reaches GitHub.
# ============================================================================
set -uo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
tpl=$root/roles/shell/templates/gh-issue.j2
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

mkdir -p "$tmp/bin"
helper=$tmp/gh-issue
printf '#!/bin/bash\nexec bash %q "$@"\n' "$tpl" >"$helper"
chmod +x "$helper"
# The stub records every call. STUB_TYPES is what the org listing returns
# (unset: the listing fails, as it does for a personal account); STUB_EDIT_FAIL
# makes the type edit fail.
cat >"$tmp/bin/gh" <<'S'
#!/bin/bash
echo "$*" >>"$STUB_LOG"
case "$1 $2" in
    "api orgs/"*)
        [[ -n "${STUB_TYPES+x}" ]] || { echo "HTTP 404" >&2; exit 1; }
        [[ -z "$STUB_TYPES" ]] || printf '%s\n' $STUB_TYPES ;;
    "issue create") echo "https://github.com/lentago/kalmia/issues/999" ;;
    "issue edit") [[ -z "${STUB_EDIT_FAIL:-}" ]] || exit 1 ;;
esac
S
chmod +x "$tmp/bin/gh"
export PATH=$tmp/bin:$PATH STUB_LOG=$tmp/stub.log
unset GH_ISSUE_DEFAULT_REPO GH_ISSUE_TYPE STUB_TYPES STUB_EDIT_FAIL
printf 'body\n' >"$tmp/body.md"

fails=0
check() { # check NAME CONDITION...
    local name=$1
    shift
    if "$@"; then echo "ok   $name"; else echo "FAIL $name"; fails=$((fails + 1)); fi
}
calls() { grep -c -- "$1" "$STUB_LOG"; }
run() { : >"$STUB_LOG"; out=$("$helper" "$@" 2>"$tmp/err"); rc=$?; }

# --- unchanged without a type ------------------------------------------------
run lentago/kalmia "A title" "$tmp/body.md"
check "no type: exit 0" test "$rc" = 0
check "no type: one create, no type flag" test "$(cat "$STUB_LOG")" = "issue create --repo lentago/kalmia --title A title --body-file $tmp/body.md"

: >"$STUB_LOG"
out=$(GH_ISSUE_DEFAULT_REPO=lentago/kalmia "$helper" "A title" <"$tmp/body.md" 2>/dev/null); rc=$?
check "default repo and stdin: still files" test "$rc" = 0 -a "$(calls 'issue create --repo lentago/kalmia')" = 1

# --- a known type ------------------------------------------------------------
export STUB_TYPES="Bug Feature Risk Debt"
run --type Risk lentago/kalmia "A title" "$tmp/body.md"
check "--type Risk: exit 0" test "$rc" = 0
check "--type Risk: files once, without the type" test "$(calls 'issue create')" = 1 -a "$(calls '--type')" = 1
check "--type Risk: then types it" test "$(tail -n 1 "$STUB_LOG")" = "issue edit https://github.com/lentago/kalmia/issues/999 --type Risk"
check "--type Risk: prints the URL" test "$out" = "https://github.com/lentago/kalmia/issues/999"

run --type=Debt lentago/kalmia "A title" "$tmp/body.md"
check "--type=Debt form" test "$rc" = 0 -a "$(tail -n 1 "$STUB_LOG")" = "issue edit https://github.com/lentago/kalmia/issues/999 --type Debt"

: >"$STUB_LOG"
out=$(GH_ISSUE_TYPE=Bug "$helper" lentago/kalmia "A title" "$tmp/body.md" 2>/dev/null); rc=$?
check "GH_ISSUE_TYPE=Bug" test "$rc" = 0 -a "$(tail -n 1 "$STUB_LOG")" = "issue edit https://github.com/lentago/kalmia/issues/999 --type Bug"

: >"$STUB_LOG"
out=$(GH_ISSUE_TYPE=Bug "$helper" --type Feature lentago/kalmia "A title" "$tmp/body.md" 2>/dev/null); rc=$?
check "--type wins over GH_ISSUE_TYPE" test "$(tail -n 1 "$STUB_LOG")" = "issue edit https://github.com/lentago/kalmia/issues/999 --type Feature"

: >"$STUB_LOG"
out=$(GH_ISSUE_DEFAULT_REPO=lentago/kalmia "$helper" --type Risk "A title" "$tmp/body.md" 2>/dev/null); rc=$?
check "--type with the default repo" test "$rc" = 0 -a "$(calls 'issue create --repo lentago/kalmia')" = 1

# --- refusals file nothing ---------------------------------------------------
run --type Bogus lentago/kalmia "A title" "$tmp/body.md"
check "unknown type: exit 2" test "$rc" = 2
check "unknown type: nothing filed" test "$(calls 'issue create')" = 0
check "unknown type: names the real ones" grep -q "it has: Bug, Feature, Risk, Debt" "$tmp/err"

run --type risk lentago/kalmia "A title" "$tmp/body.md"
check "type names match exactly" test "$rc" = 2 -a "$(calls 'issue create')" = 0

unset STUB_TYPES
run --type Risk cpitzi/some-repo "A title" "$tmp/body.md"
check "types unreadable: exit 2, nothing filed" test "$rc" = 2 -a "$(calls 'issue create')" = 0
check "types unreadable: does not guess why" grep -q "check the token and retry" "$tmp/err"

export STUB_TYPES=""
run --type Risk lentago/kalmia "A title" "$tmp/body.md"
check "no enabled types: exit 2, nothing filed" test "$rc" = 2 -a "$(calls 'issue create')" = 0
check "no enabled types: says so" grep -q "has no enabled issue types" "$tmp/err"
export STUB_TYPES="Bug Feature Risk Debt"

run --type Risk kalmia "A title" "$tmp/body.md"
check "repo without an owner: exit 2, nothing filed" test "$rc" = 2 -a "$(calls 'issue create')" = 0

run --type lentago/kalmia "A title"
check "--type with no value left for the title: usage" test "$rc" = 2 -a "$(calls 'issue create')" = 0

run --bogus lentago/kalmia "A title" "$tmp/body.md"
check "unknown option: exit 2, nothing filed" test "$rc" = 2 -a "$(calls 'issue create')" = 0

# --- the type edit fails after filing ----------------------------------------
export STUB_EDIT_FAIL=1
run --type Risk lentago/kalmia "A title" "$tmp/body.md"
check "edit fails: exit 1" test "$rc" = 1
check "edit fails: filed once, URL printed" test "$(calls 'issue create')" = 1 -a "$out" = "https://github.com/lentago/kalmia/issues/999"
check "edit fails: says not to re-run" grep -q "Do not re-run" "$tmp/err"
unset STUB_EDIT_FAIL

# --- the usage names the types -----------------------------------------------
"$helper" --help 2>"$tmp/err"; rc=$?
check "--help: exit 0, names the four types" test "$rc" = 0 -a -n "$(grep 'Bug, Feature, Risk, Debt' "$tmp/err")"

echo
if [[ $fails -gt 0 ]]; then echo "$fails failed"; exit 1; fi
echo "all passed"
