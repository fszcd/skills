#!/bin/bash

block_hook_error() {
  echo "BLOCKED: Git guardrail could not inspect the command: $1" >&2
  exit 2
}

if ! command -v jq >/dev/null 2>&1; then
  block_hook_error "jq is not installed."
fi

if ! INPUT=$(cat); then
  block_hook_error "failed to read hook input."
fi

if ! COMMAND=$(printf '%s' "$INPUT" | jq -er '.tool_input.command | select(type == "string")'); then
  block_hook_error "hook input does not contain a string at tool_input.command."
fi

tokenize() {
  local input="$1"
  local token=""
  local quote=""
  local escaped=false
  local char
  local i

  TOKENS=()

  for ((i = 0; i < ${#input}; i++)); do
    char="${input:i:1}"

    if [[ "$escaped" == true ]]; then
      token+="$char"
      escaped=false
      continue
    fi

    if [[ "$quote" == "'" ]]; then
      if [[ "$char" == "'" ]]; then
        quote=""
      else
        token+="$char"
      fi
      continue
    fi

    if [[ "$quote" == '"' ]]; then
      case "$char" in
        $'\\') escaped=true ;;
        '"') quote="" ;;
        *) token+="$char" ;;
      esac
      continue
    fi

    case "$char" in
      "'"|'"') quote="$char" ;;
      $'\\') escaped=true ;;
      ';'|'|'|'&'|'('|')'|'`')
        [[ -z "$token" ]] || TOKENS+=("$token")
        TOKENS+=("$char")
        token=""
        ;;
      $' ' | $'\t' | $'\r' | $'\n')
        [[ -z "$token" ]] || TOKENS+=("$token")
        token=""
        ;;
      *) token+="$char" ;;
    esac
  done

  [[ "$escaped" == false ]] || token+=$'\\'
  [[ -z "$token" ]] || TOKENS+=("$token")
}

is_boundary() {
  case "$1" in
    ';'|'|'|'&'|'('|')'|'`') return 0 ;;
    *) return 1 ;;
  esac
}

has_argument() {
  local expected="$1"
  shift
  local argument

  for argument in "$@"; do
    [[ "$argument" == "$expected" ]] && return 0
  done

  return 1
}

has_short_flag() {
  local expected="$1"
  shift
  local argument

  for argument in "$@"; do
    if [[ "$argument" == -?* && "$argument" != --* && "${argument#-}" == *"$expected"* ]]; then
      return 0
    fi
  done

  return 1
}

inspect_git_arguments() {
  local arguments=("$@")
  local subcommand=""
  local argument
  local i=0

  while ((i < ${#arguments[@]})); do
    argument="${arguments[i]}"
    is_boundary "$argument" && return 1

    case "$argument" in
      --help|-h|--version|-v|--exec-path|--exec-path=*|--html-path|--man-path|--info-path) return 1 ;;
      -C|-c|--git-dir|--work-tree|--namespace|--super-prefix|--config-env)
        ((i += 2))
        ;;
      -C?*|-c?*|--git-dir=*|--work-tree=*|--namespace=*|--super-prefix=*|--config-env=*)
        ((i++))
        ;;
      --no-pager|--paginate|-p|-P|--no-replace-objects|--no-lazy-fetch|--no-optional-locks|--no-advice|--bare|--literal-pathspecs|--no-literal-pathspecs|--glob-pathspecs|--noglob-pathspecs|--icase-pathspecs)
        ((i++))
        ;;
      -*)
        ((i++))
        ;;
      *)
        subcommand="$argument"
        ((i++))
        break
        ;;
    esac
  done

  [[ -n "$subcommand" ]] || return 1

  local subcommand_arguments=()
  while ((i < ${#arguments[@]})); do
    argument="${arguments[i]}"
    is_boundary "$argument" && break
    subcommand_arguments+=("$argument")
    ((i++))
  done

  case "$subcommand" in
    push)
      BLOCK_REASON="git push"
      return 0
      ;;
    reset)
      if has_argument --hard "${subcommand_arguments[@]}"; then
        BLOCK_REASON="git reset --hard"
        return 0
      fi
      ;;
    clean)
      if has_argument --force "${subcommand_arguments[@]}" || has_short_flag f "${subcommand_arguments[@]}"; then
        BLOCK_REASON="git clean with force"
        return 0
      fi
      ;;
    branch)
      if has_short_flag D "${subcommand_arguments[@]}" ||
        { (has_argument --delete "${subcommand_arguments[@]}" || has_short_flag d "${subcommand_arguments[@]}") &&
          (has_argument --force "${subcommand_arguments[@]}" || has_short_flag f "${subcommand_arguments[@]}"); }; then
        BLOCK_REASON="git branch with forced deletion"
        return 0
      fi
      ;;
    checkout|restore)
      if has_argument . "${subcommand_arguments[@]}"; then
        BLOCK_REASON="git $subcommand ."
        return 0
      fi
      ;;
  esac

  return 1
}

inspect_command() {
  local command="$1"
  local depth="${2:-0}"
  local token
  local i

  tokenize "$command"
  local tokens=("${TOKENS[@]}")

  for ((i = 0; i < ${#tokens[@]}; i++)); do
    token="${tokens[i]}"

    if [[ "$token" == git || "$token" == */git ]]; then
      inspect_git_arguments "${tokens[@]:i+1}" && return 0
    elif ((depth < 4)) && [[ "$token" == *[[:space:]]* ]]; then
      inspect_command "$token" "$((depth + 1))" && return 0
    fi
  done

  return 1
}

BLOCK_REASON=""
if inspect_command "$COMMAND"; then
  echo "BLOCKED: '$COMMAND' invokes $BLOCK_REASON. The user has prevented you from doing this." >&2
  exit 2
fi

exit 0
