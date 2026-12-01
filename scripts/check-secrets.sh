#!/bin/zsh
# Fails if any Google OAuth client ID/secret or token is tracked now or anywhere in git history.
cd "$(dirname "$0")/.." || exit 2
pattern='[0-9]+-[a-z0-9]{20,}\.apps\.googleusercontent\.com|GOCSPX-[A-Za-z0-9_-]{10,}|ya29\.[A-Za-z0-9_-]{20,}|1//[A-Za-z0-9_-]{20,}'
found=0
if git grep -nIE "$pattern" -- . ':!Config/google-oauth-template.plist' >/dev/null 2>&1; then
  echo "✗ Credentials in tracked files:"; git grep -nIE "$pattern" -- . | sed 's/:.*//' | sort -u; found=1
fi
hits=$(git log --all -p -G "$pattern" --format='%h %s' | grep -E "^[0-9a-f]{7,} " | sort -u)
if [[ -n "$hits" ]]; then echo "✗ Credentials in git history, commits:"; echo "$hits"; found=1; fi
if ! git check-ignore -q Speedate/GoogleOAuth.plist; then echo "✗ Speedate/GoogleOAuth.plist is NOT ignored"; found=1; fi
[[ $found -eq 0 ]] && echo "✓ No Google credentials in tracked files or git history; GoogleOAuth.plist is ignored."
exit $found
