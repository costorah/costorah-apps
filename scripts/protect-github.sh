#!/usr/bin/env bash
# Look at, or switch on, the GitHub protections that docs/RELEASING.md asks for (audit findings CP-11 and CP-15).
# Run it with your own GitHub login (the `gh` program, signed in as the owner of the repository):
#
#   scripts/protect-github.sh          # only looks, changes nothing
#   scripts/protect-github.sh on       # switches on what is missing, then looks again
#
# It never reads or moves a key. Where a key must be put somewhere, it says so and you do it.
set -uo pipefail
R="${COSTORAH_REPO:-muhammedimrans/Costorah_Personal}"
mode="${1:-look}"
case "$mode" in look | on) ;; *) echo "usage: $0 [on]" >&2; exit 2 ;; esac
command -v gh >/dev/null || { echo "This needs the GitHub program gh: https://cli.github.com" >&2; exit 2; }
gh auth status >/dev/null 2>&1 || { echo "Sign in first: gh auth login" >&2; exit 2; }
[ "$(gh api "repos/$R" --jq .permissions.admin 2>/dev/null)" = true ] || { echo "This login is not an administrator of $R." >&2; exit 2; }

MAIN='main: only through checked pull requests'
TAGS='release tags: never moved or deleted'
MAKE='release tags: only an administrator makes them'
open=0
say() { if [ "$1" = ok ]; then echo "  [on]   $2"; else echo "  [open] $2"; open=$((open + 1)); fi; }
is() { [ "$1" = "$2" ] && echo ok || echo no; }
ruleset() { gh api "repos/$R/rulesets" --jq ".[] | select(.name == \"$1\" and .enforcement == \"active\") | .id" 2>/dev/null | head -1; }

look() {
  open=0
  echo "$R"
  say "$([ -n "$(ruleset "$MAIN")" ] && echo ok || echo no)" "main: no force push, no deletion, changes only through a pull request whose checks passed"
  say "$([ -n "$(ruleset "$TAGS")" ] && echo ok || echo no)" "release tags (v*) cannot be moved or deleted"
  say "$([ -n "$(ruleset "$MAKE")" ] && echo ok || echo no)" "only an administrator can make a release tag"
  n=$(gh api "repos/$R/environments/release" --jq '[.protection_rules[]? | select(.type == "required_reviewers") | .reviewers[]?] | length' 2>/dev/null || true)
  say "$([ "${n:-0}" -gt 0 ] 2>/dev/null && echo ok || echo no)" "signing a release waits for your approval"
  p=$(gh api "repos/$R/environments/release/deployment-branch-policies" --jq '[.branch_policies[]? | .type + ":" + .name] | sort | join(",")' 2>/dev/null || true)
  say "$(is "$p" 'tag:v*')" "the signing key can be used by release tags only"
  in_env=$(gh api "repos/$R/environments/release/secrets" --jq '.secrets[]?.name' 2>/dev/null | grep -cx RELEASE_SIGNING_KEY || true)
  in_repo=$(gh api "repos/$R/actions/secrets" --jq '.secrets[]?.name' 2>/dev/null | grep -cx RELEASE_SIGNING_KEY || true)
  say "$([ "$in_env" = 1 ] && [ "$in_repo" = 0 ] && echo ok || echo no)" "the signing key lies in the environment 'release' and nowhere else"
  rec=$(gh api "repos/$R/actions/variables/RELEASE_RECOVERY_PUBKEY" --jq .value 2>/dev/null | grep -cE '^[A-Za-z0-9+/]{43}=$' || true)
  say "$(is "$rec" 1)" "a recovery key is built into new versions"
  say "$(is "$(gh api "repos/$R/private-vulnerability-reporting" --jq .enabled 2>/dev/null)" true)" "people can report a weakness in private"
  say "$(gh api "repos/$R/vulnerability-alerts" --silent >/dev/null 2>&1 && echo ok || echo no)" "alerts for vulnerable dependencies"
  say "$(is "$(gh api "repos/$R/automated-security-fixes" --jq .enabled 2>/dev/null)" true)" "pull requests that repair vulnerable dependencies"
  say "$(is "$(gh api "repos/$R" --jq .security_and_analysis.secret_scanning_push_protection.status 2>/dev/null)" enabled)" "pushes that hold a secret are stopped"
  echo
  if [ "$in_env" != 1 ]; then
    echo "The signing key is not in the environment. On the computer that has release-key.pem:"
    echo "  gh secret set RELEASE_SIGNING_KEY --env release --repo $R < release-key.pem"
  elif [ "$in_repo" = 1 ]; then
    echo "The signing key also lies where every workflow can read it. Remove that one:"
    echo "  gh secret delete RELEASE_SIGNING_KEY --repo $R"
  fi
  if [ "$rec" != 1 ]; then
    echo "No recovery key. On your own computer, never on a server:"
    echo "  scripts/release-keygen.sh recovery-key.pem"
    echo "  gh variable set RELEASE_RECOVERY_PUBKEY --repo $R --body 'THE PUBLIC KEY IT PRINTED'"
    echo "Then keep recovery-key.pem offline (a USB drive, or paper), away from release-key.pem."
  fi
  [ "$open" = 0 ] && echo "Everything is on." || echo "$open still open."
}

put() { # what, method, path, JSON or nothing
  local out
  if [ -n "${4:-}" ]; then out=$(printf '%s' "$4" | gh api -X "$2" "repos/$R/$3" --input - 2>&1); else out=$(gh api -X "$2" "repos/$R/$3" 2>&1); fi
  # shellcheck disable=SC2181
  if [ $? = 0 ]; then echo "  done: $1"; else echo "  NOT done: $1: $(printf '%s' "$out" | tail -1 | cut -c1-200)"; fi
}

if [ "$mode" = on ]; then
  me=$(gh api user --jq .id)
  [ -n "$(ruleset "$MAIN")" ] || put "protect main" POST rulesets '{"name":"'"$MAIN"'","target":"branch","enforcement":"active",
    "conditions":{"ref_name":{"include":["~DEFAULT_BRANCH"],"exclude":[]}},"rules":[{"type":"deletion"},{"type":"non_fast_forward"},
    {"type":"pull_request","parameters":{"required_approving_review_count":0,"dismiss_stale_reviews_on_push":false,"require_code_owner_review":false,"require_last_push_approval":false,"required_review_thread_resolution":false}},
    {"type":"required_status_checks","parameters":{"strict_required_status_checks_policy":false,"required_status_checks":[
      {"context":"test (ubuntu-latest)"},{"context":"test (windows-latest)"},{"context":"supply-chain"},{"context":"site"}]}}]}'
  # (the Mac is not on that list: GitHub often has none free, and the release itself tests on one)
  [ -n "$(ruleset "$TAGS")" ] || put "keep release tags as they are" POST rulesets '{"name":"'"$TAGS"'","target":"tag","enforcement":"active",
    "conditions":{"ref_name":{"include":["refs/tags/v*"],"exclude":[]}},"rules":[{"type":"deletion"},{"type":"non_fast_forward"},{"type":"update"}]}'
  # 5 is GitHub's number for the role "administrator"
  [ -n "$(ruleset "$MAKE")" ] || put "only an administrator makes release tags" POST rulesets '{"name":"'"$MAKE"'","target":"tag","enforcement":"active",
    "bypass_actors":[{"actor_id":5,"actor_type":"RepositoryRole","bypass_mode":"always"}],
    "conditions":{"ref_name":{"include":["refs/tags/v*"],"exclude":[]}},"rules":[{"type":"creation"}]}'
  put "your approval before a release is signed" PUT environments/release '{"wait_timer":0,"prevent_self_review":false,"reviewers":[{"type":"User","id":'"$me"'}],
    "deployment_branch_policy":{"protected_branches":false,"custom_branch_policies":true}}'
  p=$(gh api "repos/$R/environments/release/deployment-branch-policies" --jq '.branch_policies[]? | "\(.id) \(.type):\(.name)"' 2>/dev/null || true)
  grep -q 'tag:v\*$' <<<"$p" || put "the signing key only for release tags" POST environments/release/deployment-branch-policies '{"name":"v*","type":"tag"}'
  while read -r id what; do
    if [ -n "$id" ] && [ "$what" != 'tag:v*' ]; then put "the signing key no longer for $what" DELETE "environments/release/deployment-branch-policies/$id"; fi
  done <<<"$p"
  put "private reports of weaknesses" PUT private-vulnerability-reporting
  put "alerts for vulnerable dependencies" PUT vulnerability-alerts
  put "pull requests that repair them" PUT automated-security-fixes
  echo
fi
look
[ "$open" = 0 ]
