---
{
  "title": "დირექტორიები",
  "titleTemplate": ":title · CLI · Tuist",
  "description": "გაიგეთ, როგორ აწყობს Tuist კონფიგურაციის, ქეშისა და მდგომარეობის დირექტორიებს."
}
---
# დირექტორიები {#directories}

Tuist თქვენს სისტემაში ფაილებს რამდენიმე დირექტორიაში ანაწილებს, რაც ეფუძნება [XDG Base Directory Specification-ის](https://specifications.freedesktop.org/basedir-spec/basedir-spec-latest.html). ეს უზრუნველყოფს კონფიგურაციის, ქეშის და მდგომარეობის ფაილების მართვის სუფთა და სტანდარტულ გზას.

## მხარდაჭერილი გარემოს ცვლადები {#supported-environment-variables}

Tuist მხარს უჭერს როგორც სტანდარტულ XDG ცვლადებს, ასევე Tuist-ის სპეციფიკურ პრეფიქსიან ვარიანტებს. Tuist-ის სპეციფიკური ვარიანტები (პრეფიქსით `TUIST_`) უპირატესობას ანიჭებს, რაც საშუალებას გაძლევთ Tuist სხვა აპლიკაციებისგან ცალკე დააკონფიგურიროთ.

### კონფიგურაციის დირექტორია {#configuration-directory}

**გარემოს ცვლადები:**
- `TUIST_XDG_CONFIG_HOME` (პრიორიტეტულია)
- `XDG_CONFIG_HOME`

**ნაგულისხმევი:** `~/.config/tuist`

**გამოიყენება:**
- სერვერის ავტორიზაციის მონაცემები (`credentials/{host}.json`)

**მაგალითი:**
```bash
# Set Tuist-specific config directory
export TUIST_XDG_CONFIG_HOME=/custom/config
tuist auth login

# Or use standard XDG variable
export XDG_CONFIG_HOME=/custom/config
tuist auth login
```

### ქეშის დირექტორია {#cache-directory}

**გარემოს ცვლადები:**
- `TUIST_XDG_CACHE_HOME` (პრიორიტეტულია)
- `XDG_CACHE_HOME`

**ნაგულისხმევი:** `~/.cache/tuist`

**გამოიყენება:**
- **პლაგინები**: ჩამოტვირთული და კომპილირებული პლაგინების ქეში
- **ProjectDescriptionHelpers**: კომპილირებული პროექტის აღწერის ჰელპერები
- **მანიფესტები**: ქეშირებული მანიფესტის ფაილები
- **პროექტები**: გენერირებული ავტომატიზაციის პროექტების ქეში
- **EditProjects**: ქეში edit ბრძანებისთვის
- **გაშვებები**: ტესტებისა და ბილდების გაშვების ანალიტიკის მონაცემები
- **ბინარები**: ბილდის არტეფაქტების ბინარული ფაილები (გარემოებს შორის გაზიარება შეუძლებელია)
- **SelectiveTests**: შერჩევითი ტესტირების ქეში

**მაგალითი:**
```bash
# Set Tuist-specific cache directory
export TUIST_XDG_CACHE_HOME=/tmp/tuist-cache
tuist cache

# Or use standard XDG variable
export XDG_CACHE_HOME=/tmp/cache
tuist cache
```

### მდგომარეობის დირექტორია {#state-directory}

**გარემოს ცვლადები:**
- `TUIST_XDG_STATE_HOME` (პრიორიტეტულია)
- `XDG_STATE_HOME`

**ნაგულისხმევი:** `~/.local/state/tuist`

**გამოიყენება:**
- **სესიები**: სესიის ჟურნალები და ქსელური ჩანაწერები (`sessions/{uuid}/`)
- **ბლოკები**: ავთენტიფიკაციის დაბლოკვის ფაილები (`{handle}.sock`)

**მაგალითი:**
```bash
# Set Tuist-specific state directory
export TUIST_XDG_STATE_HOME=/var/log/tuist
tuist generate

# Or use standard XDG variable
export XDG_STATE_HOME=/var/log
tuist generate
```

## პრიორიტეტების თანმიმდევრობა {#precedence-order}

როდესაც Tuist ადგენს, რომელი დირექტორია გამოიყენოს, ის გარემოს ცვლადებს შემდეგი თანმიმდევრობით ამოწმებს:

1. **Tuist-ის სპეციფიკური ცვლადი** (მაგ., `TUIST_XDG_CONFIG_HOME`)
2. **სტანდარტული XDG ცვლადი** (მაგ., `XDG_CONFIG_HOME`)
3. **ნაგულისხმევი მდებარეობა** (მაგ., `~/.config/tuist`)

ეს საშუალებას გაძლევთ:
- გამოიყენოთ სტანდარტული XDG ცვლადები თქვენი ყველა აპლიკაციის თანმიმდევრული ორგანიზებისთვის
- გადაფაროთ Tuist-ის სპეციფიკური ცვლადებით, როდესაც Tuist-ისთვის განსხვავებული მდებარეობები გჭირდებათ
- დაეყრდნოთ გონივრულ ნაგულისხმევ მნიშვნელობებს ყოველგვარი კონფიგურაციის გარეშე

## გამოყენების ხშირი შემთხვევები {#common-use-cases}

### Tuist-ის იზოლაცია პროექტის მიხედვით {#isolating-tuist-per-project}

შესაძლო გსურთ Tuist-ის ქეშისა და მდგომარეობის იზოლაცია პროექტის მიხედვით:

```bash
# In your project's .envrc (using direnv)
export TUIST_XDG_CACHE_HOME="$PWD/.tuist/cache"
export TUIST_XDG_STATE_HOME="$PWD/.tuist/state"
export TUIST_XDG_CONFIG_HOME="$PWD/.tuist/config"
```

### CI/CD გარემოები {#ci-cd-environments}

CI გარემოებში შესაძლო გსურთ დროებითი დირექტორიების გამოყენება:

```yaml
# GitHub Actions example
env:
  TUIST_XDG_CACHE_HOME: /tmp/tuist-cache
  TUIST_XDG_STATE_HOME: /tmp/tuist-state

jobs:
  build:
    runs-on: macos-latest
    steps:
      - uses: actions/checkout@v4
      - run: tuist generate
      - name: Upload logs
        if: failure()
        uses: actions/upload-artifact@v4
        with:
          name: tuist-logs
          path: /tmp/tuist-state/logs/*.log
```

### გამართვა იზოლირებული დირექტორიებით {#debugging-with-isolated-directories}

პრობლემების გამართვისას, შესაძლო გსურთ სუფთა გარემო:

```bash
# Create temporary directories for debugging
export TUIST_XDG_CACHE_HOME=$(mktemp -d)
export TUIST_XDG_STATE_HOME=$(mktemp -d)
export TUIST_XDG_CONFIG_HOME=$(mktemp -d)

# Run Tuist commands
tuist generate

# Clean up when done
rm -rf $TUIST_XDG_CACHE_HOME $TUIST_XDG_STATE_HOME $TUIST_XDG_CONFIG_HOME
```
