#!/usr/bin/env bash
# Pushes a CI run's screenshots and logs to their own branch (replaced each run), so they can be looked at
# without downloading artifacts. Usage: publish_screens.sh <folder> <branch>
# Needs GH_TOKEN (the workflow's GITHUB_TOKEN with contents: write). The token goes in a header for this
# one push only, never into a remote URL or git config.
set -euo pipefail

DIR=$1
BRANCH=$2
[ -d "$DIR" ] || { echo "Nothing to publish in $DIR"; exit 0; }

cd "$DIR"
{
  echo "# $BRANCH"
  echo
  echo "Commit ${GITHUB_SHA} on ${GITHUB_REF_NAME}"
  echo "Run ${GITHUB_SERVER_URL}/${GITHUB_REPOSITORY}/actions/runs/${GITHUB_RUN_ID}"
} > README.md
rm -rf .git
git init -q -b "$BRANCH"
git config user.name "spotlist-ci"
git config user.email "spotlist-ci@users.noreply.github.com"
git add -A
git commit -qm "Screens for ${GITHUB_SHA::7}"
auth=$(printf 'x-access-token:%s' "$GH_TOKEN" | base64 | tr -d '\n')
git -c "http.extraheader=AUTHORIZATION: basic $auth" \
  push -f "${GITHUB_SERVER_URL}/${GITHUB_REPOSITORY}.git" "HEAD:refs/heads/$BRANCH"
