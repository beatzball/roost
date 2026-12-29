# Tests can shrink the vocabulary without changing the installed lists.
roost_pane_name__words() {
  ROOST_PANE_NAME_WORDS_DIR="${ROOST_NAME_WORDS:-${BASH_SOURCE[0]%/*}/roost-names}"
}

# Names follow the issued ID set across servers sharing one state home.
roost_pane_name__root() {
  roost_pane_id__state_root || return 1
  ROOST_PANE_NAME_ROOT="$ROOST_PANE_ID_STATE_ROOT/roost/names"
}

# Most targets are already lowercase. Keep that path entirely in bash and
# reject nonletters before tr so it cannot strip a trailing newline.
roost_pane_name_shape() {
  local LC_ALL=C pattern='^[a-z]{3,10}(-[a-z]{3,10}){1,2}$' rest
  ROOST_PANE_NAME_TEXT="$1"
  case "$1" in *[!a-zA-Z-]*) return 1 ;; *[A-Z]*)
    ROOST_PANE_NAME_TEXT="$(printf '%s' "$1" | tr A-Z a-z)" || return 1 ;;
  esac
  [[ "$ROOST_PANE_NAME_TEXT" =~ $pattern ]] || return 1
  rest="${ROOST_PANE_NAME_TEXT#*-}"
  [ "$rest" = "${rest#*-}" ] || [ "${rest%%-*}" != "${ROOST_PANE_NAME_TEXT%%-*}" ]
}

# Shape has already bounded the word count. Only the last word is a noun.
roost_pane_name_listed() {
  local rest="$1"
  roost_pane_name__words
  while [[ "$rest" = *-* ]]; do
    grep -qxF "${rest%%-*}" "$ROOST_PANE_NAME_WORDS_DIR/adjectives" 2>/dev/null || return 1
    rest="${rest#*-}"
  done
  grep -qxF "$rest" "$ROOST_PANE_NAME_WORDS_DIR/nouns" 2>/dev/null
}

# Even a burned name stays reserved if the lists change later.
roost_pane_name_known() {
  roost_pane_name__root && [ -f "$ROOST_PANE_NAME_ROOT/${1:0:2}/$1" ]
}

# Issued names are the common case, so consult the lists only on a miss.
roost_pane_name_is() {
  roost_pane_name_shape "$1" || return 1
  roost_pane_name_known "$ROOST_PANE_NAME_TEXT" || roost_pane_name_listed "$ROOST_PANE_NAME_TEXT"
}

# noclobber exposes an empty file before printf writes the line. Link a
# complete file in the same directory so even a racing reader sees the line.
roost_pane_name__create() (
  local path="$1" dir="${1%/*}" tmp rc=2
  umask 077
  [ ! -e "$path" ] && [ ! -L "$path" ] || return 1
  mkdir -p "$dir" || return 2
  tmp="$(mktemp "$dir/.name.XXXXXXXX")" || return 2
  if printf '%s\n' "$2" > "$tmp"; then
    if ln "$tmp" "$path" 2>/dev/null; then
      rc=0
    elif [ -e "$path" ] || [ -L "$path" ]; then
      rc=1
    fi
  fi
  rm -f "$tmp" || return 2
  return "$rc"
)

# Only a whole number of cycles through the list gives each line equal odds.
roost_pane_name__random() {
  local n="$1" value
  (( n > 0 && n <= 65536 )) || return 1
  while :; do
    value="$(od -An -N2 -tu2 /dev/urandom)" || return 1
    [ -n "$value" ] || return 1
    if (( value < 65536 - 65536 % n )); then
      ROOST_PANE_NAME_RANDOM=$((value % n))
      return 0
    fi
  done
}

# Reuse the caller's snapshot on retries. A standalone draw needs its own.
# A single distinct adjective cannot supply a second, different word.
roost_pane_name__draw() {
  if [ -z "${adjective_count:-}" ]; then
    local -a adjectives nouns
    local adjective_count=0 noun_count=0 distinct=0
    roost_pane_name__words
    roost_pane_name__load || return 1
  fi
  local count="${#adjectives[@]}" first second
  [ "$1" = 2 ] || [ "$distinct" = 1 ] || return 1
  roost_pane_name__random "$count" || return 1
  first="${adjectives[ROOST_PANE_NAME_RANDOM]}"
  if [ "$1" = 3 ]; then
    while :; do
      roost_pane_name__random "$count" || return 1
      second="${adjectives[ROOST_PANE_NAME_RANDOM]}"
      [ "$second" != "$first" ] && break
    done
    first="$first-$second"
  fi
  roost_pane_name__random "${#nouns[@]}" || return 1
  ROOST_PANE_NAME_DRAWN="$first-${nouns[ROOST_PANE_NAME_RANDOM]}"
}

# The first ID file wins forever, even if damage makes it unreadable.
roost_pane_name__winner() {
  local name
  [ -f "$1" ] && IFS= read -r name < "$1" && roost_pane_name_shape "$name" || return 1
  ROOST_PANE_NICK="$ROOST_PANE_NAME_TEXT"
}

# A private snapshot keeps line numbers stable through all 64 attempts.
# Reject unusable lists before any entry can become a file name.
roost_pane_name__load() {
  local file word LC_ALL=C pattern='^[a-z]{3,10}$'
  for file in adjectives nouns; do
    [ -f "$ROOST_PANE_NAME_WORDS_DIR/$file" ] || return 1
    while IFS= read -r word; do
      [[ "$word" =~ $pattern ]] || return 1
      if [ "$file" = adjectives ]; then
        adjectives[adjective_count++]="$word"
        [ "$word" = "${adjectives[0]}" ] || distinct=1
      else
        nouns[noun_count++]="$word"
      fi
    done < "$ROOST_PANE_NAME_WORDS_DIR/$file" || return 1
  done
  (( adjective_count > 0 && adjective_count <= 65536 && noun_count > 0 && noun_count <= 65536 ))
}

# Reserve the name first. A crash or a lost race for the ID burns that
# reservation permanently, since only the ID file chooses the winner.
roost_pane_name_for() {
  local id="$1" file name path try words=2
  local -a adjectives nouns
  local adjective_count=0 noun_count=0 distinct=0
  ROOST_PANE_NICK=""
  roost_pane_id_parse "$id" && [ "$id" = "$ROOST_PANE_ID" ] || return 1
  roost_pane_name__root || return 1
  file="$ROOST_PANE_NAME_ROOT/ids/${id:2:2}/$id"
  if [ -e "$file" ]; then
    roost_pane_name__winner "$file"
    return
  fi
  roost_pane_name__words
  if ! roost_pane_name__load 2>/dev/null; then
    echo "roost: cannot read the pane name lists in $ROOST_PANE_NAME_WORDS_DIR" >&2
    return 1
  fi
  for ((try=0; try<64; try++)); do
    if [ "$try" = 32 ]; then
      [ "$distinct" = 1 ] || break
      words=3
    fi
    roost_pane_name__draw "$words" || return 1
    name="$ROOST_PANE_NAME_DRAWN"
    path="$ROOST_PANE_NAME_ROOT/${name:0:2}/$name"
    roost_pane_name__create "$path" "$id" || {
      [ "$?" = 1 ] && continue
      return 1
    }
    if roost_pane_name__create "$file" "$name"; then
      ROOST_PANE_NICK="$name"
      return 0
    else
      [ "$?" = 1 ] || return 1
    fi
    roost_pane_name__winner "$file"
    return
  done
  echo 'roost: no free pane names; add words to the lists' >&2
  return 1
}

# A one-sided reservation must never deliver to the pane that won another
# name. Keep the parser's output local until both directions check out.
roost_pane_name_resolve() {
  local name="$1" id file winner
  ROOST_PANE_ID=""
  roost_pane_name_shape "$name" && roost_pane_name_known "$name" || return 1
  IFS= read -r id < "$ROOST_PANE_NAME_ROOT/${name:0:2}/$name" || return 1
  file="$ROOST_PANE_NAME_ROOT/ids/${id:2:2}/$id"
  if [[ "$id" = p-* ]] && roost_pane_id_parse "$id" && [ "$id" = "$ROOST_PANE_ID" ] &&
     [ -f "$file" ] && IFS= read -r winner < "$file" && [ "$winner" = "$name" ]; then
    return 0
  fi
  ROOST_PANE_ID=""
  return 1
}
