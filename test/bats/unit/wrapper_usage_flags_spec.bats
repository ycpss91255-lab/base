#!/usr/bin/env bats

check_usage() {
  awk -v label="${1##*/} $2" '
    function fail(message) { print label ": " message; failed = 1 }
    FILENAME != "-" {
      if (/^main\(\)/) in_main = 1
      if (in_main && /case "\$1" in/) parsing = 1
      if (parsing && $1 == "esac") parsing = in_main = 0
      if (parsing && /^[[:space:]]+-.*\)/) {
        sub(/\).*/, "")
        gsub(/[[:space:]]/, "")
        n = split($0, flags, /[|]/)
        for (i = 1; i <= n; i++) {
          sub(/=\*$/, "", flags[i])
          if (flags[i] ~ /^--?[[:alnum:]][[:alnum:]-]*$/) parsed[flags[i]] = 1
        }
      }
      next
    }
    /^  -/ {
      option = ""
      for (i = 1; i <= NF; i++) {
        flag = $i
        sub(/,$/, "", flag)
        if (flag !~ /^--?[[:alnum:]][[:alnum:]-]*$/) break
        shown[flag] = 1
        option = flag
        if ($i !~ /,$/) break
      }
    }
    !/^  / { option = "" }
    option { description[option] = description[option] " " $0 }
    END {
      if (!length(parsed) || !length(shown)) fail("empty flag set")
      for (f in parsed) if (!(f in shown)) fail("missing " f)
      for (f in shown) if (!(f in parsed)) fail("extra " f)
      for (f in shown) {
        gsub(/setup\.toml/, "", description[f])
        if ((f == "--gui" || f == "--no-x11-cookie") && description[f] !~ /setup/)
          fail(f " missing setup")
      }
      if ("--gui" in shown && !index(description["--gui"], "--gui auto|force|off"))
        fail("--gui missing auto|force|off")
      exit failed
    }
  ' "$1" -
}

@test "build and run help match parser flags and describe GUI setup in every locale" {
  local wrapper lang failed=0
  for wrapper in /source/dist/script/docker/wrapper/{build,run}.sh; do
    for lang in en zh-TW zh-CN ja; do
      run bash "$wrapper" --lang "$lang" --help
      [ "$status" -eq 0 ]
      check_usage "$wrapper" "$lang" <<< "$output" || failed=1
    done
  done
  [ "$failed" -eq 0 ]
}
