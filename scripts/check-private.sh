#!/bin/zsh
# Standing rule (owner 2026-12-06): nothing from the private screenshots (real classes, times, dates, names, rooms) is
# ever copied into committed files. Blocks a commit whose added lines contain distinctive text read from
# tests/private-fixtures (the screenshots' own text and their expectation files).
#   scripts/check-private.sh          check what's staged (the pre-commit hook runs this)
#   scripts/check-private.sh --all    check every tracked file
# The private text is cached in evidence/private-tokens.txt (git-ignored), rebuilt when a private fixture changes.
cd "$(dirname "$0")/.." || exit 2
fixtures=tests/private-fixtures
cache=evidence/private-tokens.txt
mkdir -p evidence
[[ -d $fixtures ]] || { echo "✓ No private fixtures here."; exit 0; }

newest=$(ls -t $fixtures/* 2>/dev/null | head -1)  # includes allow.txt
if [[ ! -s $cache || $newest -nt $cache || $0 -nt $cache ]]; then
  raw=$(mktemp)
  # What the screenshots say, as the reader sees it ("y … h … x … w … <text>").
  for img in $fixtures/*.(png|jpg|jpeg|heic)(N); do
    DUMP=$(basename $img) swift run -q --package-path Packages/SpeedateCore capturecheck 2>/dev/null \
      | sed -nE 's/^ +y +[-0-9.]+ +h +[-0-9.]+ +x +[-0-9.]+ +w +[-0-9.]+ +(.*)$/\1/p' >> $raw
  done
  # What the expectation files say (titles, places, times).
  grep -hE '^(event [0-9]+|best):' $fixtures/*.txt | sed -E 's/^(event [0-9]+|best): *//' | tr '|' '\n' >> $raw
  # Distinctive pieces only: a cell with a digit (rooms, course numbers, times, dates) or a long phrase; not generic
  # words (headers, "Enrolled", "Not Applicable", weekday names) or a bare number.
  sed -E 's/ · /\n/g; s/^[[:space:]]+|[[:space:]]+$//g' $raw \
    | awk 'length($0) >= 6 && ($0 ~ /[0-9]/ && $0 ~ /[A-Za-z]/ || length($0) >= 14)' \
    | grep -viE '^(not applicable|waitlist status|grade type|letter grade|final exam location|class website not available|total enrolled units|mandatory letter grade|weekly .*\(guess\)|all-day|deadline|unknown|-|\*)$' \
    | grep -vE '^(Mon|Tue|Wed|Thu|Fri|Sat|Sun)[a-z]* [A-Z][a-z]{2} [0-9]{1,2}( [0-9]{4})?$' \
    | grep -viE 'when do classes start|which week|which year|^(winter|fall|spring|summer|autumn) (quarter |semester )?20[0-9]{2}$|^grade type|^•? ?(lec|dis|lab|sem|sec)[a-z]* ?[0-9]+[a-z]?( enrolled)?$' \
    | sort -u > $cache
  # Pieces that are only coincidences (e.g. the default hour of a typed "fri 2pm"), listed in the git-ignored
  # tests/private-fixtures/allow.txt, one per line.
  if [[ -s $fixtures/allow.txt ]]; then grep -vxF -f $fixtures/allow.txt $cache > $cache.tmp; mv $cache.tmp $cache; fi
  # Course codes on their own ("BIO 12", "GEO SCI M7B", "Earth Science 140"), matched as whole words below.
  grep -oE '\b([A-Z]{2,6}( [A-Z]{2,6})?|[A-Z][a-z]{3,}( [A-Z][a-z]{3,})?) [A-Z]?[0-9]{2,3}[A-Z]{0,2}\b' $raw \
    | grep -vE '^(Hall|Building|Room|Week|Midterm|Section|Final|Problem|Lecture|Discussion|Units|Total|Page|Quiz|Exam|Pavilion|Center|Library)\b|\b(Hall|Building|Room|Pavilion|Center|Library) ' \
    | sort -u > ${cache%.txt}-courses.txt
  # Shortened forms (review 2026-12-06), also matched as whole words:
  #  - a building's first word and its room ("Oak Hall 1234" → "Oak 1234");
  #  - a course number on its own when it has letters in it ("M7B", "27B");
  #  - an instructor's surname ("Lee, K" → "Lee");
  #  - a written date in its short form ("May 2, 2031" → "May 2 2031", "May 2, 2031").
  { grep -oE '\b[A-Z][a-z]+( [A-Z][a-z]+){0,2} [0-9]{3,4}[A-Z]?\b' $raw | grep -vE '^(Week|Units?|Total|Page|Section|Lecture|Discussion|Problem|Quiz|Exam|Final|Midterm)\b' \
      | sed -E 's/^([A-Z][a-z]+).* ([0-9]{3,4}[A-Z]?)$/\1 \2/'
    grep -oE '\b[A-Z]?[0-9]{1,3}[A-Z]{1,2}\b|\b[A-Z][0-9]{1,3}[A-Z]?\b' $raw | grep -vE '^[0-9]+(AM|PM|ST|ND|RD|TH|A|P)$' | awk 'length($0) >= 3'
    grep -oE '^[A-Z][a-z]{2,}, [A-Z]\.?$' $raw | sed -E 's/,.*//'
    grep -oE '\b(January|February|March|April|May|June|July|August|September|October|November|December) [0-9]{1,2}, 20[0-9]{2}\b' $raw \
      | while read m d y; do echo "${m:0:3} ${d%,} $y"; echo "${m:0:3} $d $y"; done
  } | sort -u > ${cache%.txt}-short.txt
  if [[ -s $fixtures/allow.txt ]]; then grep -vxF -f $fixtures/allow.txt ${cache%.txt}-short.txt > $cache.tmp; mv $cache.tmp ${cache%.txt}-short.txt; fi
  cat ${cache%.txt}-short.txt >> ${cache%.txt}-courses.txt; sort -u -o ${cache%.txt}-courses.txt ${cache%.txt}-courses.txt
  rm -f $raw
fi
courses=${cache%.txt}-courses.txt

# Whole files to skip (the owner's own made-up syllabi that happen to share a course number): "file:<path>" lines in allow.txt.
skip=(); [[ -s $fixtures/allow.txt ]] && for f in $(sed -nE 's/^file://p' $fixtures/allow.txt); do skip+=(":!$f"); done
if [[ $1 == --all ]]; then
  text=$(git grep -nIiF -f $cache -- . ':!tests/private-fixtures' $skip 2>/dev/null; git grep -nIiwF -f $courses -- . ':!tests/private-fixtures' $skip 2>/dev/null)
else
  # Added lines of the staged change, with their file names.
  text=$(git diff --cached -U0 --no-color -- . ':!tests/private-fixtures' $skip | awk '/^\+\+\+ /{f=substr($0,7)} /^\+[^+]/{print f": "substr($0,2)}' \
         | { tee >(grep -iF -f $cache) >(grep -iwF -f $courses) >/dev/null; } | sort -u)
fi
if [[ -n $text ]]; then
  echo "✗ Text from your private screenshots in what's being committed (use made-up values):"
  echo "$text" | cut -c1-200 | head -30
  echo "  Matched pieces:"; { echo "$text" | grep -oiF -f $cache; echo "$text" | grep -oiwF -f $courses; } | sort -u | head -20 | sed 's/^/    /'
  exit 1
fi
echo "✓ Nothing from the private screenshots ($(wc -l < $cache | tr -d ' ') distinctive pieces and $(wc -l < $courses | tr -d ' ') course codes, rooms, names and dates checked)."
