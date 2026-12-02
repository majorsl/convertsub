#!/usr/bin/env bash
# Version 1.2.7-single
#
# Subtitle normalization/removal for a single MKV file.
#
# Usage: ./convertsub.sh [--sdh] /path/to/file.mkv
#
#   --sdh   Only remove SDH/CC/HI tracks; keep non-English subtitles.
#           (Default behavior removes SDH tracks AND non-English tracks.)
#
# Uses mkvmerge for stream analysis/remux and mkvpropedit for
# metadata-only changes.
#
# Single-file mode:
#   - No lockfile, no abort file, no tty watcher, no directory walk.
#   - Exit 0 on success.
#   - Exit 1 on mkvmerge/mkvpropedit failure.
#   - Exit 2 on usage / missing file error.
#   - Exit 3 on missing dependency.
#
# 1.2.7 changes:
#   - Kept undefined-language (und) tracks are named with UND_LABEL
#     (default "English (und)") instead of the bare text "und", matching
#     the metadata script. The language tag itself is not changed.
#
# 1.2.6 changes:
#   - Tracks with an undefined language (und) are no longer assumed to be
#     English when their title names another language, such as "Hong Kong
#     Traditional". In the default mode they are removed as non-English;
#     with --sdh they are kept and their title is left untouched.
#
# 1.2.5 changes:
#   - "Director's Cut" and similar titles (a "cut" word with no
#     "commentary" word) are no longer treated as commentary.
#   - mkvmerge exit code 1 (warnings only) is no longer treated as a
#     failure; the remuxed output is valid and is now kept. Only exit
#     code 2 or higher is an error.
#
# 1.2.4 changes:
#   - Commentary titles keep their original role/name text
#     ("Commentary by Director Harold Remis" ->
#      "English Director Commentary - Harold Remis").
#   - Broader commentary detection (director, cast, producer, writer,
#     filmmaker, composer, cinematographer, editor, ...).
#   - SDH detection uses whole-word matching, so names such as
#     "Hitchcock" or "Phil" are no longer mistaken for CC/HI.
#   - Title cleanup no longer uses xargs (breaks on apostrophes).
#   - Cleanup-only title changes are now written (compared to raw title).
#
# Note: sed patterns use GNU extensions (\b, I flag). Linux only.

MKVMERGE="/usr/bin/"
MKVPROPEDIT="/usr/bin/mkvpropedit"
JQ="/usr/bin/"

# Name used for kept tracks whose language tag is undefined (und).
UND_LABEL="English (und)"

# --- Required programs ---
if ! command -v "${JQ}jq" &> /dev/null; then
    echo "❌ jq could not be found. Please install it."
    exit 3
fi

if ! command -v "${MKVMERGE}mkvmerge" &> /dev/null; then
    echo "❌ mkvmerge could not be found. Please install it."
    exit 3
fi

if [[ ! -x "$MKVPROPEDIT" ]]; then
    echo "❌ mkvpropedit could not be found at $MKVPROPEDIT"
    exit 3
fi

# --- Text helpers ---

# Lowercase, replace punctuation with spaces, pad with spaces so that
# whole-word matching is a simple substring test.
norm_words() {
    printf ' %s ' "$(printf '%s' "$1" |
        tr '[:upper:]' '[:lower:]' |
        sed -E 's/[^[:alnum:]]+/ /g')"
}

# has_word "<title>" "<word>"  -> true if <word> appears as a whole word
has_word() {
    local n
    n=$(norm_words "$1")
    [[ "$n" == *" $2 "* ]]
}

# Trim and collapse whitespace without xargs (xargs breaks on quotes).
trim() {
    sed -E 's/[[:space:]]+/ /g; s/^ //; s/ $//' <<< "$1"
}

# Guess a language from words in a track title, for tracks whose language
# tag is undefined. Prints a language name, or nothing if none is found.
# "English" wins if it appears anywhere. Whole words only.
#   "Hong Kong Traditional" -> Chinese
#   "Latin American"        -> Spanish
infer_lang_from_title() {
    local n pair
    n="$(norm_words "$1")"

    if [[ "$n" == *" english "* ]]; then
        echo "English"
        return 0
    fi

    local map=(
        "chinese:Chinese" "mandarin:Chinese" "cantonese:Chinese"
        "traditional:Chinese" "simplified:Chinese" "hong kong:Chinese"
        "taiwan:Chinese" "taiwanese:Chinese"
        "japanese:Japanese" "korean:Korean" "french:French"
        "german:German" "spanish:Spanish" "castilian:Spanish"
        "latin american:Spanish" "portuguese:Portuguese"
        "brazilian:Portuguese" "italian:Italian" "russian:Russian"
        "arabic:Arabic" "dutch:Dutch" "flemish:Dutch" "swedish:Swedish"
        "norwegian:Norwegian" "danish:Danish" "finnish:Finnish"
        "polish:Polish" "czech:Czech" "slovak:Slovak"
        "slovenian:Slovenian" "croatian:Croatian" "serbian:Serbian"
        "bulgarian:Bulgarian" "romanian:Romanian" "hungarian:Hungarian"
        "ukrainian:Ukrainian" "turkish:Turkish" "greek:Greek"
        "hebrew:Hebrew" "hindi:Hindi" "tamil:Tamil" "telugu:Telugu"
        "thai:Thai" "vietnamese:Vietnamese" "indonesian:Indonesian"
        "malay:Malay" "filipino:Filipino" "tagalog:Filipino"
        "persian:Persian" "farsi:Persian" "catalan:Catalan"
    )

    for pair in "${map[@]}"; do
        if [[ "$n" == *" ${pair%%:*} "* ]]; then
            echo "${pair#*:}"
            return 0
        fi
    done

    return 0
}

is_sdh() {
    local title="$1"
    local hearing="$2"

    [[ "$hearing" == "1" ]] && return 0

    local n
    n=$(norm_words "$title")

    # Whole-word matching only.
    [[ "$n" == *" sdh "* ||
       "$n" == *" cc "* ||
       "$n" == *" hi "* ||
       "$n" == *" hearing "* ||
       "$n" == *" deaf "* ||
       "$n" == *" caption "* ||
       "$n" == *" captions "* ]]
}

is_commentary() {
    local w
    local found=1

    for w in commentary commentaries commentator commentators comments \
             director directors cast producer producers writer writers \
             screenwriter screenwriters filmmaker filmmakers composer \
             composers cinematographer cinematographers editor editors; do
        if has_word "$1" "$w"; then
            found=0
            break
        fi
    done

    [[ "$found" -ne 0 ]] && return 1

    # "Director's Cut" and similar are not commentary tracks.
    if has_word "$1" cut &&
       ! has_word "$1" commentary &&
       ! has_word "$1" commentaries; then
        return 1
    fi

    return 0
}

# Builds "<Lang> [Role[ & Role]] Commentary[ - Names]" from an existing title.
format_commentary() {
    local lang="$1" title="$2"
    local roles=() role_str="" names label

    if has_word "$title" director || has_word "$title" directors; then
        roles+=("Director")
    fi
    if has_word "$title" cast; then
        roles+=("Cast")
    fi
    if has_word "$title" producer || has_word "$title" producers; then
        roles+=("Producer")
    fi
    if has_word "$title" writer || has_word "$title" writers ||
       has_word "$title" screenwriter || has_word "$title" screenwriters; then
        roles+=("Writer")
    fi
    if has_word "$title" filmmaker || has_word "$title" filmmakers; then
        roles+=("Filmmaker")
    fi
    if has_word "$title" composer || has_word "$title" composers; then
        roles+=("Composer")
    fi
    if has_word "$title" cinematographer || has_word "$title" cinematographers; then
        roles+=("Cinematographer")
    fi
    if has_word "$title" editor || has_word "$title" editors; then
        roles+=("Editor")
    fi

    if [[ ${#roles[@]} -gt 0 ]]; then
        role_str=$(printf '%s & ' "${roles[@]}")
        role_str="${role_str% & } "
    fi

    # Whatever remains after removing boilerplate/role/language words
    # is treated as the person's name(s).
    names=$(printf '%s' "$title" | sed -E "
        s/[][(){}]/ /g
        s/\b(english|eng|japanese|chinese|korean|french|spanish|german|italian|russian|portuguese|audio|cut|commentary|commentaries|commentator|commentators|comments|track|by|with|featuring|feat|the|forced|default|subtitles?|subs?|pgs|und|directors?|cast|producers?|writers?|screenwriters?|filmmakers?|composers?|cinematographers?|editors?)\b([’']s)?//Ig
        s/[[:space:]]+/ /g
        s/^([[:space:]]|[-,:&]|and )+//I
        s/([[:space:]]|[-,:&])+\$//
        s/ and\$//I
    ")
    names=$(trim "$names")

    label="${role_str}Commentary"
    if [[ -n "$names" ]]; then
        echo "$lang $label - $names"
    else
        echo "$lang $label"
    fi
}

normalize_lang() {
    local lang="$1"

    # Use the base language from BCP 47-style tags such as en-US or khk-Cyrl.
    lang="${lang%%[-_]*}"

    case "$lang" in
        en|eng) echo "English" ;;
        ja|jpn) echo "Japanese" ;;
        zh|zho|chi) echo "Chinese" ;;
        ko|kor) echo "Korean" ;;
        fr|fra|fre) echo "French" ;;
        es|spa) echo "Spanish" ;;
        de|ger|deu) echo "German" ;;
        it|ita) echo "Italian" ;;
        ru|rus) echo "Russian" ;;
        pt|por) echo "Portuguese" ;;
        *) echo "$1" ;;
    esac
}

# --- Argument handling ---
SDH_ONLY=0
if [[ "$1" == "--sdh" ]]; then
    SDH_ONLY=1
    shift
fi

if [[ -z "$1" ]]; then
    echo "Usage: $0 [--sdh] <file.mkv>"
    exit 2
fi

INPUT_FILE="$1"

if [[ ! -f "$INPUT_FILE" ]]; then
    echo "❌ File not found: $INPUT_FILE"
    exit 2
fi

# --- Processing ---
echo "🎬 Processing: $INPUT_FILE"

json=$("${MKVMERGE}mkvmerge" -J "$INPUT_FILE") || {
    echo "⚠️ Error reading file: $INPUT_FILE"
    exit 1
}

tracks_json=$(echo "$json" | "${JQ}jq" -c '.tracks[] | select(.type=="subtitles")')

if [[ -z "$tracks_json" ]]; then
    echo "ℹ️ No subtitle tracks found — nothing to do."
    exit 0
fi

tracks_to_keep=()
original_ids=()

subtitle_ordinal=0

track_name_args=()
propedit_args=()

tracks_removed=0
metadata_changed=0

while IFS= read -r track; do
    [[ -z "$track" ]] && continue

    id=$(echo "$track" | "${JQ}jq" -r '.id')

    # Prefer the IETF language tag when present.
    # This prevents tracks such as:
    #   language=und, language_ietf=khk-Cyrl
    # from incorrectly being treated as undefined.
    lang=$(echo "$track" | "${JQ}jq" -r '
        .properties.language_ietf //
        .properties.language //
        "und"
    ')

    lang_base="${lang%%[-_]*}"

    title=$(echo "$track" | "${JQ}jq" -r '.properties.track_name // ""')
    hearing=$(echo "$track" | "${JQ}jq" -r '.properties.hearing_impaired // 0')
    forced=$(echo "$track" | "${JQ}jq" -r '.properties.forced // 0')

    original_ids+=("$id")

    propedit_track=$((subtitle_ordinal + 1))
    ((subtitle_ordinal++))

    if is_sdh "$title" "$hearing"; then
        echo "💬 SDH detected on track ID $id → removing"
        tracks_removed=1
        continue
    fi

    # Undefined language: let the title decide if it names a language.
    inferred_lang=""
    if [[ "$lang_base" == "und" ]]; then
        inferred_lang="$(infer_lang_from_title "$title")"
    fi

    if [[ "$SDH_ONLY" -eq 1 ]]; then
        tracks_to_keep+=("$id")
    else
        if [[ -n "$inferred_lang" && "$inferred_lang" != "English" ]]; then
            echo "🧹 Removing track ID $id (language undefined, title says $inferred_lang)"
            tracks_removed=1
            continue
        fi

        if [[ "$lang_base" != "en" &&
              "$lang_base" != "eng" &&
              "$lang_base" != "und" ]]; then
            echo "🧹 Removing non-English subtitle track ID $id ($lang)"
            tracks_removed=1
            continue
        fi

        tracks_to_keep+=("$id")
    fi

    # --sdh mode keeps non-English tracks; leave an undefined-language
    # track that names another language exactly as it is.
    if [[ -n "$inferred_lang" && "$inferred_lang" != "English" ]]; then
        echo "ℹ️  Track ID $id is undefined but titled \"$title\" ($inferred_lang) - leaving its title alone"
        continue
    fi

    if [[ "$lang_base" == "und" ]]; then
        nice_lang="$UND_LABEL"
    else
        nice_lang=$(normalize_lang "$lang")
    fi

    raw_title="$title"

    # Strip junk words (word-bounded, so names like "Subramanian" survive).
    clean_title=$(sed -E 's/\b([Ss]ubtitles?|[Pp][Gg][Ss]|[Ss]ubs?|[Dd]efault)\b//g' <<< "$raw_title")
    clean_title=$(trim "$clean_title")

    if is_commentary "$clean_title"; then
        new_title=$(format_commentary "$nice_lang" "$clean_title")
    else
        new_title="$nice_lang"
    fi

    [[ "$forced" == "1" ]] && new_title="$new_title (Forced)"

    # Compare against the RAW title so cleanup-only changes still get written.
    if [[ "$raw_title" != "$new_title" ]]; then
        echo "🏷️  Subtitle track ID $id title -> \"$new_title\""

        track_name_args+=(
            "--track-name"
            "$id:$new_title"
        )

        propedit_args+=(
            --edit "track:s$propedit_track"
            --set "name=$new_title"
        )

        metadata_changed=1
    fi
done <<< "$tracks_json"

echo "📌 Tracks to keep (IDs): ${tracks_to_keep[*]}"

if (( tracks_removed == 1 )); then
    if [[ ${#tracks_to_keep[@]} -eq 0 ]]; then
        echo "🧹 No subtitle tracks remain after filtering - muxing file with no subtitles."
    fi

    output_file="${INPUT_FILE%.mkv}-no-subtitles.mkv"

    keep_args=()

    if [[ ${#tracks_to_keep[@]} -gt 0 ]]; then
        keep_args=(
            --subtitle-tracks
            "$(IFS=,; echo "${tracks_to_keep[*]}")"
        )
    else
        keep_args=(--no-subtitles)
    fi

    echo "🔄 Subtitle removal requires a remux..."

    "${MKVMERGE}mkvmerge" -o "$output_file" \
        "${keep_args[@]}" \
        "${track_name_args[@]}" \
        "$INPUT_FILE"
    rc=$?

    # mkvmerge: 0 = success, 1 = finished with warnings (output is valid),
    # 2 = error (output is not usable).
    if [[ "$rc" -ge 2 ]]; then
        echo "⚠️ Error processing file: $INPUT_FILE (mkvmerge exit code $rc)"
        rm -f "$output_file"
        exit 1
    fi

    if [[ "$rc" -eq 1 ]]; then
        echo "⚠️ mkvmerge finished with warnings; keeping the output."
    fi

    if [[ -f "$output_file" ]]; then
        mv -f "$output_file" "$INPUT_FILE"
        echo "✅ Successfully updated file: $INPUT_FILE"
        exit 0
    else
        echo "⚠️ Error: New file was not created."
        exit 1
    fi

elif (( metadata_changed == 1 )); then
    echo "🏷️ Updating subtitle metadata in place..."

    "${MKVPROPEDIT}" \
        "$INPUT_FILE" \
        "${propedit_args[@]}"

    result=$?

    if [[ "$result" -eq 0 ]]; then
        echo "✅ Subtitle metadata updated in place: $INPUT_FILE"
        exit 0
    elif [[ "$result" -eq 1 ]]; then
        echo "⚠️ Subtitle metadata updated with warnings: $INPUT_FILE"
        exit 0
    else
        echo "❌ Error updating subtitle metadata: $INPUT_FILE"
        exit 1
    fi

else
    echo "ℹ️ No subtitle changes needed — skipping mux."
    exit 0
fi
