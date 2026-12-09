# claude-profile — 소프트웨어 요구사항 명세서

| 항목 | 값 |
|---|---|
| 버전 | 0.1 (초안) |
| 날짜 | 2026-12-05 |
| 상태 | 초안. 소유자가 아직 검토하지 않았다. |
| 표준 | ISO/IEC/IEEE 29148:2018, 9.6절 (SRS 구성) |
| 영어판 | [requirements.md](requirements.md) |

## 1. 개요

### 1.1 목적

이 문서는 `claude-profile`의 요구사항을 규정한다.
`claude-profile`은 한 사람이 macOS나 리눅스 컴퓨터 한 대에서 Claude Code 계정 여러 개에 동시에 로그인해 둘 수 있게 하는 명령줄 도구다. 윈도우용 PowerShell 구현은 3.8절에 있다.
독자는 도구의 소유자와, 도구를 구현하거나 시험하거나 변경하는 사람이다.

### 1.2 범위

Claude Code는 설정 디렉터리 하나에 로그인 하나를 보관한다.
계정을 여러 개 쓰는 공식 방법은 `CLAUDE_CONFIG_DIR` 환경 변수로 계정마다 디렉터리를 따로 주는 것이다(참고 문헌 R2).
이 작업을 손으로 하면 단계가 많다. 디렉터리를 만들고, 별칭을 만들고, 설정을 공유하거나 복사하고, 계정 데이터는 빼고, MCP 서버를 다시 등록하고, 로그인해야 한다.

`claude-profile`은 이 단계들을 명령 하나로 처리한다.

도구가 하는 일:

- 프로필을 만들고, 목록을 보여 주고, 갱신하고, 삭제한다.
- 기존 프로필의 사용자 설정을 공유(심볼릭 링크)하거나 복제(복사)한다.
- 프로필마다 런처 명령을 만든다.
- 프로필의 Claude Code 로그인과 로그아웃을 시작한다.

도구가 하지 않는 일:

- 계정을 자동으로 고르거나 바꾸지 않는다(예: 사용량 한도에 도달했을 때).
- 여러 사람이 로그인 하나를 같이 쓰게 하지 않는다.
- 로그인을 봇, 스케줄러, 게이트웨이, 프록시에 연결하지 않는다.
- 대화 기록, 자동 메모리, 자격 증명을 프로필 사이에 복사하지 않는다.
- Claude 데스크톱 앱과 IDE 확장은 변경하지 않는다.

### 1.3 제품 개요

#### 1.3.1 제품 관점

`claude-profile`은 `claude` 명령을 감싸는 도구다.
도구가 변경하는 파일은 프로필 루트와 런처 디렉터리 안에 있다. 공유 링크가 가리키는 파일은 Claude Code가 변경한다.
로그인 상태는 `claude auth status`로만 읽는다.

```
사용자 ──> claude-profile ──> claude (CLAUDE_CONFIG_DIR=<프로필 디렉터리>)
              │
              ├── <프로필 루트>/<이름>/              프로필마다 설정 디렉터리 하나
              └── <런처 디렉터리>/claude-<이름>      프로필마다 런처 하나
```

#### 1.3.2 제품 기능

| 명령 | 기능 |
|---|---|
| `add` | 프로필을 만들고, 설정을 적용하고, 런처를 만들고, 로그인을 시작한다 |
| `sync` | 원본의 설정을 기존 프로필에 다시 적용한다 |
| `list` | 모든 프로필과 로그인 상태를 보여 준다 |
| `login`, `logout` | 프로필에 로그인하거나 로그아웃한다 |
| `run` | 프로필로 Claude Code를 시작한다 |
| `path` | 프로필의 설정 디렉터리를 출력한다 |
| `remove` | 프로필과 런처를 삭제한다 |
| `help`, `version` | 사용법이나 버전을 보여 준다 |

#### 1.3.3 사용자 특성

사용자는 macOS나 리눅스 터미널에서 Claude Code를 쓰는 개발자다.
사용자는 셸 명령을 안다. 설정 디렉터리의 내부 구조는 몰라도 된다.

#### 1.3.4 제한 사항

- L1. API 키 없이 한 Claude Console 로그인 두 개는 분리되지 않는다. Claude Code가 이 종류의 로그인을 설정 디렉터리 밖에 저장하기 때문이다(R2).
- L2. 훅 스크립트와 상태 줄 명령에 절대 경로 `~/.claude/...`가 들어 있으면 계속 기본 디렉터리를 쓴다.
- L3. 링크 모드에서는 링크한 모든 프로필이 `settings.json` 하나를 같이 쓴다. 한 프로필에서 바꾼 내용(권한 규칙, 플러그인 사용 여부, 모델)이 모두에 적용된다.
- L4. 5.1절의 동작 가운데 일부는 Anthropic이 문서로 보장하지 않는다. Claude Code가 업데이트되면 바뀔 수 있다.
- L5. 새 프로필을 처음 대화형으로 시작하면 Claude Code의 초기 설정 화면이 나온다.

### 1.4 정의

| 용어 | 정의 |
|---|---|
| 설정 디렉터리 | Claude Code가 설정, 기록, 플러그인, 로그인에 쓰는 디렉터리. `CLAUDE_CONFIG_DIR`로 정한다. |
| 기본 디렉터리 | 기본 설정 디렉터리인 `~/.claude`. 전역 설정 파일은 `~/.claude.json`이다. |
| 프로필 | 이 도구가 관리하는, 이름이 있는 설정 디렉터리. 이름 `default`는 기본 디렉터리를 가리킨다. |
| 프로필 루트 | 모든 프로필이 들어 있는 디렉터리. 기본값은 `~/.claude-profiles`다. |
| 런처 | 프로필로 Claude Code를 시작하는 실행 파일 `claude-<이름>`. |
| 런처 디렉터리 | 런처가 들어 있는 디렉터리. 기본값은 `~/.local/bin`이다. |
| 설정 항목 | 설정 디렉터리의 항목 가운데 사용자가 직접 작성하는 것(R3): `settings.json`, `CLAUDE.md`, `keybindings.json`, `commands`, `skills`, `agents`, `output-styles`, `rules`, `workflows`, `themes`. |
| 플러그인 항목 | 설정 디렉터리의 `plugins` 항목. |
| 계정 상태 | 설정 디렉터리의 나머지 항목 전부. 예: `.claude.json`, `.credentials.json`, `projects`, `history.jsonl`, `sessions`, `remote-settings.json`, `policy-limits.json`, `backups`. |
| 원본 | 설정을 가져오는 프로필. |
| 링크 모드 | 프로필에 원본 설정 항목을 가리키는 심볼릭 링크를 둔다. |
| 복사 모드 | 프로필에 원본 설정 항목의 독립된 복사본을 둔다. |
| 빈 모드 | 프로필에 설정 항목도 플러그인 항목도 두지 않는다. |

## 2. 참고 문헌

| ID | 참고 문헌 |
|---|---|
| R1 | ISO/IEC/IEEE 29148:2018, Systems and software engineering — Life cycle processes — Requirements engineering |
| R2 | Claude Code 문서, "Authentication"의 "Log in with multiple accounts"와 "Credential management" 절. https://code.claude.com/docs/en/authentication |
| R3 | Claude Code 문서, "The .claude directory". https://code.claude.com/docs/en/claude-directory |
| R4 | Claude Code 문서, "Environment variables". https://code.claude.com/docs/en/env-vars |
| R5 | Claude Code 문서, 플러그인 로딩(`installed_plugins.json`, `known_marketplaces.json`, `synced/`). https://code.claude.com/docs/en/plugins/loading |
| R6 | Claude Code 문서, "MCP"(사용자 범위, `claude mcp add-json`). https://code.claude.com/docs/en/mcp |
| R7 | anthropics/claude-code 이슈 78162, "Atomic write to ~/.claude/settings.json fails ... when the file is a symlink-to-a-symlink"(2026-12-05 기준 열려 있음). https://github.com/anthropics/claude-code/issues/78162 |

## 3. 요구사항

요구사항마다 식별자가 있다. 4절에 식별자별 검증 방법이 있다.

### 3.1 기능

#### 3.1.1 공통 규칙

**FR-001 프로필 이름.**
도구는 새 프로필 이름이 `^[a-z0-9][a-z0-9_-]{0,31}$`에 맞고 `default`나 `profile`이 아닐 때만 받아들여야 한다.
도구는 이름 `default`를 `--from`, `login`, `logout`, `run`, `path`의 인자로만 받아들여야 한다.

**FR-002 경로.**
도구는 아래 경로를 써야 한다. 환경 변수가 설정되어 있고 비어 있지 않으면 그 값이 기본값을 대신한다.

| 경로 | 기본값 | 환경 변수 |
|---|---|---|
| 프로필 루트 | `$HOME/.claude-profiles` | `CLAUDE_PROFILE_HOME` |
| 기본 디렉터리 | `$HOME/.claude` | `CLAUDE_PROFILE_BASE` |
| 런처 디렉터리 | `$HOME/.local/bin` | `CLAUDE_PROFILE_BIN` |

프로필 `<이름>`의 설정 디렉터리는 `<프로필 루트>/<이름>`이어야 한다.

**FR-003 호출마다 정하는 설정 디렉터리.**
이름이 있는 프로필로 `claude`를 호출할 때마다, 도구는 `CLAUDE_CONFIG_DIR`을 프로필 디렉터리의 절대 경로로 설정해야 한다.
`default`로 `claude`를 호출할 때마다, 기본 디렉터리가 `$HOME/.claude`이면 도구는 환경에서 `CLAUDE_CONFIG_DIR`을 제거해야 한다. 그렇지 않으면 `CLAUDE_CONFIG_DIR`을 기본 디렉터리로 설정해야 한다.
호출자의 환경에 있는 `CLAUDE_CONFIG_DIR` 값이 결과를 바꾸지 않아야 한다.

**FR-004 종료 상태와 메시지.**
도구는 성공하면 상태 0으로, 실행 중 실패하면 1로, 사용법 오류면 2로 종료해야 한다.
사용법 오류는 알 수 없는 명령, 알 수 없는 옵션, 빠진 인자, 잘못된 프로필 이름, 함께 쓸 수 없는 옵션이다.
도구는 오류와 경고 메시지를 표준 오류에 써야 한다.

**FR-005 필요한 프로그램.**
`help`와 `version`을 뺀 모든 명령에는 `PATH`에 `claude`와 `jq`가 있어야 한다.
둘 중 하나가 없으면, 도구는 없는 프로그램의 이름을 알리고 상태 1로 종료해야 하며 아무것도 변경하지 않아야 한다.

**FR-006 로그인 덮어쓰기 경고.**
프로필에 저장된 로그인보다 우선하는 설정이 있다(R2). 도구는 아래 조건마다 경고를 출력해야 한다.

- 환경에 `ANTHROPIC_API_KEY`, `ANTHROPIC_AUTH_TOKEN`, `CLAUDE_CODE_OAUTH_TOKEN` 가운데 하나가 설정되어 있다. `add`, `list`, `login`, `run`에 적용한다.
- 원본의 `settings.json`에 `apiKeyHelper` 키가 있거나, 그 `env` 객체에 `ANTHROPIC_API_KEY`나 `ANTHROPIC_AUTH_TOKEN`이 있다. `settings.json`을 적용하는 `add`와 `sync`에 적용한다.

경고에는 변수나 키의 이름이 있어야 한다. 값은 없어야 한다.

#### 3.1.2 `add`

사용법: `claude-profile add <name> [--link | --copy | --empty] [--from <profile>] [--except <item>[,<item>...]] [--with-mcp] [--no-login] [--email <address>]`

**FR-010 프로필 만들기.**
`add <name>`은 아래 단계를 이 순서로 수행해야 한다.

1. 사전 조건을 확인한다(FR-011).
2. 프로필 디렉터리와 메타데이터를 만든다(FR-024).
3. 설정 항목과 플러그인 항목을 적용한다(FR-012 ~ FR-017).
4. `--with-mcp`가 있으면 MCP 서버를 추가한다(FR-019).
5. 런처를 만든다(FR-020).
6. `--no-login`이 없으면 로그인을 시작한다(FR-022).

**FR-011 사전 조건.**
도구는 무엇이든 변경하기 전에 아래 조건을 확인해야 한다. 조건 하나라도 거짓이면, 도구는 이유를 출력하고 아무것도 변경하지 않아야 한다.

- 이름이 FR-001을 따른다.
- 프로필 디렉터리가 없다.
- 런처 경로에 파일이 없거나, 거기 있는 파일이 이 도구가 만든 런처다(FR-020).
- `--link`, `--copy`, `--empty` 가운데 많아야 하나만 있다.
- 빈 모드가 아니면 원본이 있다.
- `--except`의 이름은 모두 설정 항목 이름이거나 `plugins`다. 또는 `--except`의 값이 `none`이다.
- `--empty`가 `--from`이나 `--except`와 함께 있지 않다.
- `--email`이 `--no-login`과 함께 있지 않다.

거짓인 조건이 사용법 오류(FR-004)면 종료 상태는 2여야 한다. 그렇지 않으면 종료 상태는 1이어야 한다.

**FR-012 링크 모드.**
링크 모드가 기본 모드다.
원본에 있는 설정 항목마다, 도구는 프로필 디렉터리에 심볼릭 링크를 만들어야 한다.
링크 대상은 원본 항목의 절대 실제 경로여야 하며, 심볼릭 링크는 모두 풀려 있어야 한다.

> 근거: Claude Code는 `settings.json`을 쓸 때 링크를 하나만 푼다. 링크 두 개가 이어져 있으면 가운데 링크가 없어진다(R7).

**FR-013 복사 모드.**
`--copy`가 있으면, 원본에 있는 설정 항목마다 도구는 프로필 디렉터리에 독립된 복사본을 만들어야 한다.
원본 항목이 심볼릭 링크면, 도구는 링크가 가리키는 파일이나 디렉터리를 복사해야 한다.
원본 디렉터리 안에 있는 심볼릭 링크는 복사본에서도 심볼릭 링크로 남아야 한다.
도구는 먼저 복제 복사를 요청해야 한다. macOS(APFS)에서는 `cp -c`, 리눅스(예: Btrfs, XFS)에서는 `cp --reflink=always`다. 복제 복사가 실패하면, 도구는 완성되지 않은 복사본을 삭제하고 일반 복사를 해야 한다.

> 근거: 원본과 대상이 서로 다른 볼륨에 있으면 `cp -c`는 "Cross-device link"로 실패한다. 2026-12-05에 측정했다.

**FR-014 빈 모드.**
`--empty`가 있으면, 도구는 설정 항목도 플러그인 항목도 적용하지 않아야 한다.

**FR-015 플러그인 항목.**
링크 모드와 복사 모드에서 원본에 `plugins` 디렉터리가 있으면, 도구는 FR-013의 복사 방법으로 그 디렉터리를 프로필 디렉터리에 복사해야 한다. 도구는 `plugins`에 링크를 만들지 않아야 한다.
복사한 뒤 도구는 아래 작업을 해야 한다.

1. 복사본에서 `plugins/synced`와 `plugins/.trash`를 삭제한다.
2. 복사본의 `plugins/installed_plugins.json`과 `plugins/known_marketplaces.json`에서, 원본 `plugins` 디렉터리의 경로와 같거나 그 경로와 `/`로 시작하는 문자열 값을 모두 바꾼다. 바꾼 값은 프로필의 `plugins` 디렉터리 경로로 시작해야 한다. 문자열의 나머지 부분은 그대로여야 한다.

원본 `plugins` 디렉터리의 경로에는 두 형태가 있다. 실제 경로와 `<원본의 설정 디렉터리>/plugins`다. 도구는 두 형태를 모두 바꿔야 한다.

> 근거: `plugins/synced`는 claude.ai 계정 하나에 속한다(R3, R5). 두 JSON 파일에는 절대 설치 경로가 들어 있다. 경로를 바꾸지 않으면, 새 프로필에서 플러그인을 제거하거나 정리할 때 원본의 파일이 삭제될 수 있다.

**FR-016 원본.**
`--from <profile>`은 원본을 정해야 한다. 기본 원본은 `default`다.
원본은 `default`이거나 이미 있는 프로필일 수 있다.

**FR-017 제외.**
`--except <item>[,<item>...]`은 지정한 설정 항목과 `plugins`를 FR-012, FR-013, FR-015에서 제외해야 한다.
값 `none`은 빈 제외 목록이 되어야 한다.

**FR-018 계정 상태.**
도구는 원본의 계정 상태 항목을 복사하거나, 링크하거나, 옮기거나, 읽지 않아야 한다.
예외는 FR-019의 읽기 하나뿐이다.

> 근거: 대화 기록, 메모리, MCP 연결에는 한 계정 안에만 있어야 하는 데이터가 들어 있을 수 있다.

**FR-019 MCP 서버.**
`--with-mcp`가 없으면, 도구는 프로필에 MCP 서버를 추가하지 않아야 한다.
`--with-mcp`가 있으면, 도구는 원본의 전역 설정 파일에서 최상위 객체 `mcpServers`만 읽어야 한다.
그 객체의 서버마다, 도구는 새 프로필로 `claude mcp add-json --scope user <서버 이름> -`를 호출해야 한다. 서버 정의는 표준 입력으로 넘겨야 한다.
도구는 추가한 서버의 이름을 출력해야 한다. 서버 정의는 출력하지 않아야 한다.
프로필의 전역 설정 파일은 `<프로필 디렉터리>/.claude.json`이다. `default`는 `<기본 디렉터리>/.claude.json`이 있으면 그 파일이고, 없으면 `$HOME/.claude.json`이다.

> 근거: 서버 정의에는 토큰이 들어 있을 수 있다. 표준 입력으로 넘기면 정의가 프로세스 목록에 드러나지 않는다. `claude mcp add-json`은 문서에 있는 인터페이스다(R6). Claude Code는 Claude Code 세션 안에서 이 호출을 거부한다. 그때는 FR-023이 적용된다.

**FR-020 런처.**
도구는 `<런처 디렉터리>/claude-<name>` 파일을 모드 `0755`로 만들어야 한다. 런처 디렉터리가 없으면 만들어야 한다.
런처는 `CLAUDE_CONFIG_DIR`을 프로필 디렉터리의 절대 경로로 설정해야 한다. 그다음 자신을 `claude`로 교체하고 받은 인자를 모두 그대로 넘겨야 한다.
런처에는 표시 줄 `# claude-profile launcher`가 있어야 한다. 도구는 이 줄이 있는 파일만 자기가 만든 런처로 취급해야 한다.

**FR-021 런처 디렉터리가 `PATH`에 없을 때.**
런처 디렉터리가 `PATH`의 항목이 아니면, `add`는 그 디렉터리를 `PATH`에 추가하는 줄을 안내로 출력해야 한다.
도구는 셸 시작 파일을 편집하지 않아야 한다(NFR-004).

**FR-022 로그인.**
`--no-login`이 없으면, `add`는 5단계 뒤에 새 프로필로 `claude auth login`을 호출해야 한다. `--email <address>`가 있으면, 도구는 그 호출에 `--email <address>`를 넘겨야 한다.
로그인이 실패하거나 사용자가 취소하면, 도구는 프로필을 그대로 두고, 로그인을 다시 시작하는 명령을 출력하고, 상태 0으로 종료해야 한다.

**FR-023 반쯤 만든 프로필을 남기지 않기.**
FR-010의 2단계부터 5단계 사이에서 단계 하나가 실패하면, 도구는 이번 호출에서 만든 프로필 디렉터리와 런처를 삭제해야 한다. 그다음 상태 1로 종료해야 한다.

**FR-024 메타데이터.**
도구는 `<프로필 디렉터리>/.claude-profile/meta` 파일을 써야 한다. 이 파일에는 아래 키마다 `key=value` 줄이 하나씩 있어야 한다: `mode`(`link`, `copy`, `empty` 가운데 하나), `source`, `except`, `created`(ISO 8601 날짜와 시각), `tool_version`.

#### 3.1.3 `sync`

사용법: `claude-profile sync <name> [--link | --copy] [--from <profile>] [--except <item>[,<item>...]] [--plugins]`

**FR-030 설정 다시 적용하기.**
`sync <name>`은 기존 프로필에 FR-012 또는 FR-013을 FR-016, FR-017과 함께 적용해야 한다.
모드, 원본, 제외 항목은 옵션에서 가져온다. 옵션이 없으면 메타데이터의 값을 쓴다.
결정된 모드가 `empty`면, 도구는 이유를 출력하고 상태 2로 종료해야 한다.
`sync`가 성공하면, 도구는 사용한 값을 메타데이터에 써야 한다.

**FR-033 `sync`의 플러그인 항목.**
`sync`는 `--plugins`가 있을 때만 FR-015를 적용해야 한다. `--plugins`가 없으면, `sync`는 프로필의 `plugins` 항목을 변경하지 않아야 한다.
`--plugins`와 `plugins`를 지정한 `--except` 옵션이 함께 있으면, 도구는 이유를 출력하고 상태 2로 종료해야 한다.
`--plugins`가 있고 메타데이터의 제외 항목에 `plugins`가 있으면, 도구는 FR-015를 적용해야 한다. 그다음 `plugins`를 뺀 제외 항목을 메타데이터에 써야 한다.

> 근거: `plugins` 디렉터리는 크고, 프로필에는 원본에 없는 플러그인이 있을 수 있다.

**FR-031 교체하기 전 백업.**
`sync`가 프로필의 항목을 교체하기 전에, 그 항목이 일반 파일이나 디렉터리면 도구는 항목을 `<프로필 디렉터리>/.claude-profile/backup/<YYYYMMDD-HHMMSS>/`로 옮겨야 한다.
이미 있는 심볼릭 링크는 백업 없이 교체해야 한다.
항목을 하나라도 옮겼으면, 도구는 백업 디렉터리를 출력해야 한다.
원본에 없는 프로필 항목은 변경하지 않아야 한다.

**FR-032 계정 상태 유지.**
`sync`는 프로필의 계정 상태를 변경하지 않아야 한다. 프로필은 로그인된 채로 있어야 한다.

#### 3.1.4 `login`, `logout`, `list`, `run`, `path`

**FR-040 `login`.**
`claude-profile login <name> [-- <options>]`는 프로필로 `claude auth login`을 호출해야 한다. 도구는 `--` 뒤의 인자를 그 호출에 그대로 넘겨야 한다.
종료 상태는 그 호출의 종료 상태여야 한다.

**FR-041 `logout`.**
`claude-profile logout <name>`은 프로필로 `claude auth logout`을 호출해야 한다. 종료 상태는 그 호출의 종료 상태여야 한다.

**FR-042 `list`.**
`claude-profile list`는 머리글 줄 하나를 출력해야 한다. 그다음 `default`의 줄 하나와 프로필마다 줄 하나를 이름순으로 출력해야 한다.
각 줄에는 아래 열이 있어야 한다.

| 열 | 내용 |
|---|---|
| `NAME` | 프로필 이름 |
| `MODE` | 메타데이터의 `mode`. `default`는 `base`. 메타데이터가 없으면 `?`. |
| `SOURCE` | 메타데이터의 `source`. `default`는 `-`. |
| `LOGIN` | `loggedIn`이 true면 `claude auth status --json`의 `email` 값. `loggedIn`이 false면 `-`. 상태를 읽을 수 없으면 `?`. |
| `PLAN` | 같은 출력의 `subscriptionType` 값. 값이 없으면 `-`. |
| `LAUNCHER` | 이 도구의 런처가 있으면 `claude-<name>`. 없으면 `-`. `default`는 `claude`. |

**FR-043 `run`.**
`claude-profile run <name> [arguments...]`는 자신을 프로필의 `claude`로 교체하고(FR-003) 인자를 그대로 넘겨야 한다.

**FR-044 `path`.**
`claude-profile path <name>`은 프로필 설정 디렉터리의 절대 경로를 표준 출력에 출력해야 한다.

**FR-045 없는 프로필.**
`sync`, `login`, `logout`, `run`, `path`, `remove`의 프로필이 없으면, 도구는 이유를 출력하고 상태 1로 종료해야 한다.

#### 3.1.5 `remove`

사용법: `claude-profile remove <name> [--yes]`

**FR-050 확인.**
`--yes`가 없으면, `remove`는 프로필의 대화 기록과 메모리가 삭제된다고 사용자에게 알려야 한다. 그다음 표준 입력에서 한 줄을 읽어야 한다.
도구는 그 줄이 프로필 이름과 같을 때만 계속해야 한다. 같지 않으면, 도구는 아무것도 변경하지 않고 상태 1로 종료해야 한다.

**FR-051 동작.**
`remove`는 아래 단계를 이 순서로 수행해야 한다.

1. 프로필로 `claude auth logout`을 호출한다. 이 호출이 실패해도 삭제를 멈추지 않아야 한다.
2. 런처가 이 도구의 런처면 삭제한다(FR-020).
3. 프로필 디렉터리를 삭제한다.

> 근거: 로그아웃하면 Claude Code가 그 프로필의 저장된 로그인을 지운다. macOS에서는 키체인 항목이고, 리눅스에서는 설정 디렉터리 안의 자격 증명 파일이다.

**FR-052 삭제 안전.**
`remove`는 프로필 루트의 바로 아래에 있고 FR-024의 메타데이터 파일이 들어 있는 디렉터리만 삭제해야 한다.
메타데이터 파일이 없으면, 도구는 이유를 출력하고 아무것도 변경하지 않으며 상태 1로 종료해야 한다.
`remove`는 심볼릭 링크를 따라가지 않아야 한다. 원본의 파일은 변경되지 않아야 한다.
`remove`는 이름 `default`를 받아들이지 않아야 한다.

#### 3.1.6 `help`, `version`

**FR-060 도움말과 버전.**
`claude-profile help`, `claude-profile --help`, `claude-profile -h`는 사용법을 표준 출력에 출력하고 상태 0으로 종료해야 한다.
`claude-profile version`과 `claude-profile --version`은 도구 버전을 표준 출력에 출력하고 상태 0으로 종료해야 한다.
명령 없이 실행한 `claude-profile`은 표준 입력과 표준 출력이 터미널이면 FR-061의 메뉴를 시작해야 한다. 터미널이 아니면 사용법을 표준 오류에 출력하고 상태 2로 종료해야 한다.

**FR-061 메뉴.**
`claude-profile menu`는 명령을 묻고, 이어서 그 명령의 값을 한 단계씩 물어야 한다. `add`는 이름, 모드, 원본, 제외 항목, MCP 서버, 로그인, 이메일 주소를 묻고, `sync`는 프로필, 모드, 플러그인 항목을 묻는다. 나머지 명령은 프로필을 묻는다.
- 도구는 답마다 확인하고, 잘못된 답이면 다시 물어야 한다.
- 프로필은 기존 프로필의 번호 목록에서 고른다. 도구는 사용자의 답 없이 프로필을 고르면 안 된다(NFR-009).
- `add`와 `sync`는 실행 전에 전체 명령을 보여 주고, 확인을 받은 뒤에만 실행해야 한다.
- 명령은 사용자가 직접 입력한 것과 똑같이 동작해야 한다(FR-010~FR-052). `remove`의 확인(FR-050)은 그대로 남는다.
- 표준 입력이 끝나면 메뉴는 상태 0으로 종료해야 한다. 인자가 있는 `menu`는 사용 오류다.

### 3.2 성능 요구사항

**NFR-006 복사 시간.**
원본과 프로필 루트가 같은 APFS 볼륨에 있을 때, 1.1 GB인 `plugins` 디렉터리에 대해 `add --copy --no-login`은 30초 이내에 끝나야 한다.

> 2026-12-05 측정: 1.1 GB의 복제 복사에 3.9초가 걸렸다. 실제 기본 디렉터리로 실행한 `add --copy --no-login`은 14초가 걸렸다. 볼륨의 사용 공간은 9 MB 늘었다.

### 3.3 사용성 요구사항

**NFR-010 메시지.**
도구는 메시지를 영어로 써야 한다.
`add`가 성공하면, 도구는 런처 이름과 프로필을 시작하는 명령을 출력해야 한다.

### 3.4 인터페이스 요구사항

- 명령줄 인터페이스는 3.1.2 ~ 3.1.6절에 있다.
- 환경 변수는 FR-002에 있다.
- 도구가 쓰는 `claude` 명령은 `auth login`, `auth logout`, `auth status --json`, `mcp add-json --scope user <name> -`다.
- 파일 인터페이스는 메타데이터 파일(FR-024)과 런처(FR-020)다.

### 3.5 논리 데이터베이스 요구사항

해당 없음. 도구는 FR-024의 메타데이터 파일만 저장한다.

### 3.6 설계 제약

**NFR-001 플랫폼.**
도구는 macOS 15에서, macOS가 제공하는 프로그램(`/bin/bash` 3.2, `/usr/bin/jq`, `/bin/realpath`, `cp`)과 Claude Code 2.1.336 이상으로 동작해야 한다.
도구는 Bash 4 이상, GNU coreutils, `jq` 1.6 이상이 있는 리눅스에서도 동작해야 한다. `realpath`가 없으면 `readlink`로 링크를 따라가야 한다.
Linux와 WSL에서의 동작은 요구사항이 아니다.

**NFR-007 구현.**
도구는 Bash 3.2로 실행되는 Bash 스크립트 하나여야 한다.
`shellcheck`는 스크립트와 시험 스크립트에서 지적 사항을 보고하지 않아야 한다.

**NFR-004 셸 시작 파일.**
도구는 셸 시작 파일(예: `~/.zshrc`, `~/.zshenv`, `~/.bash_profile`)을 만들거나 편집하지 않아야 한다.

**NFR-009 명시적 선택.**
도구는 사용자가 명령에 프로필 이름을 주거나 그 프로필의 런처를 쓸 때만 그 프로필로 Claude Code를 시작해야 한다.
도구에는 프로필을 자동으로 고르거나 바꾸는 기능이 없어야 한다.

### 3.7 소프트웨어 시스템 속성

**NFR-002 자격 증명.**
도구는 키체인 항목이나 `.credentials.json` 파일을 직접 읽거나, 쓰거나, 삭제하지 않아야 한다. `claude auth login`, `claude auth logout`, `claude auth status`만 써야 한다.
도구는 토큰, 키, MCP 서버 정의를 출력에 쓰지 않아야 한다.

**NFR-003 원본 유지.**
`add`, `sync`, `remove`는 원본의 설정 디렉터리와 원본의 전역 설정 파일에서 파일을 만들거나, 변경하거나, 삭제하지 않아야 한다.

**NFR-005 파일 모드.**
도구는 프로필 루트, 프로필 디렉터리, `.claude-profile` 디렉터리를 모드 `0700`으로 만들어야 한다.

**NFR-008 실제 계정 없이 하는 시험.**
FR-002의 환경 변수 세 개와 `PATH`의 대체 `claude` 프로그램이 있으면, 모든 명령은 `$HOME/.claude`, `$HOME/.claude.json`, 키체인에 접근하지 않고 동작해야 한다.

### 3.8 지원 정보

- `bin/claude-profile.ps1`은 이 명세를 Windows PowerShell 5.1과 PowerShell 7용으로 구현한다. 다른 점은 다음과 같다. 런처는 표시 줄이 `rem claude-profile launcher`인 `claude-<name>.cmd`다(FR-020). `jq`가 필요 없다(FR-005). link 모드에서 심볼릭 링크를 만들 수 없으면 디렉터리는 정션이 되고, 파일은 심볼릭 링크(개발자 모드나 관리자 권한)가 필요하다. 만들 수 없으면 `add`가 실패하고 FR-023이 적용된다(FR-012). 복사에 복제 단계가 없다(FR-013). NFR-005의 파일 모드는 적용되지 않는다. 테스트는 `tests/run-tests.ps1`이다. macOS의 PowerShell 7에서만 시험했고, 윈도우에서의 동작은 아직 시연하지 않았다.
- 프로젝트는 시험 스크립트 `tests/run-tests.sh`를 제공한다. 이 스크립트는 임시 디렉터리와 대체 `claude` 프로그램을 쓴다.
- 설치와 사용법은 `README.md`와 `README.ko.md`에 있다.

## 4. 검증

방법: **T** = `tests/run-tests.sh`로 하는 자동 시험. **D** = 실제 Claude Code로 하는 시연. **I** = 스크립트 검사.

| 요구사항 | 방법 | 검증 |
|---|---|---|
| FR-001 | T | 유효한 이름과 잘못된 이름. `add`는 `default`와 `profile`을 거부한다 |
| FR-002 | T | 시험의 모든 경로가 임시 디렉터리 아래에 있다 |
| FR-003 | T | 대체 `claude`가 `CLAUDE_CONFIG_DIR`을 기록한다. 호출자의 값은 무시된다. `default`에는 값이 없다 |
| FR-004 | T | 사용법 오류마다 종료 상태 2. 메시지는 표준 오류에 있다 |
| FR-005 | T | `claude`가 없는 `PATH`, 그다음 `jq`가 없는 `PATH`: 상태 1, 만들어진 파일 없음 |
| FR-006 | T | 환경과 `settings.json` 각각에 대해, 이름은 있고 값은 없는 경고 |
| FR-010 | T | 대체 `claude`의 기록에 남은 호출 순서. 결과 파일 |
| FR-011 | T | 거짓인 사전 조건마다: 메시지가 있고, 만들어지거나 변경된 파일이 없다 |
| FR-012 | T, D | 링크가 실제 경로를 가리킨다. 링크인 원본 항목은 풀린다. D: 링크를 거쳐 설정을 써도 링크가 유지된다 |
| FR-013 | T, D | 복사본은 링크가 아니다. 복사본을 바꿔도 원본은 바뀌지 않는다. 디렉터리 안의 링크는 링크로 남는다. 복제를 강제로 실패시키면 일반 복사를 한다. D: APFS에서 복제 |
| FR-014 | T | 프로필에 설정 항목과 `plugins`가 없다 |
| FR-015 | T, D | `plugins`는 링크가 아니라 디렉터리다. `synced`와 `.trash`가 없다. 두 JSON 파일에 원본 경로가 두 형태 모두 남아 있지 않다. 앞부분만 같은 경로는 그대로다. D: `claude plugin list`가 플러그인을 보여 준다 |
| FR-016 | T | 다른 프로필을 `--from`으로 지정, 링크 모드와 복사 모드 |
| FR-017 | T | 제외한 항목이 없다. 알 수 없는 항목 이름은 상태 2. `none`은 빈 목록이 된다 |
| FR-018 | T | 원본의 계정 상태 항목이 프로필에 없다 |
| FR-019 | T | 옵션이 없을 때: `mcp` 호출 없음. 옵션이 있을 때: 서버마다 호출 하나, 정의는 표준 입력, 출력에는 이름만 |
| FR-020 | T | 모드 `0755`, 표시 줄, `CLAUDE_CONFIG_DIR`과 인자가 대체 `claude`에 전달된다. 다른 프로그램의 파일은 교체하지 않는다 |
| FR-021 | T | 런처 디렉터리가 `PATH`에 없으면 안내가 있다. 있으면 안내가 없다 |
| FR-022 | T, D | `--email`이 있는 `auth login` 호출. 로그인이 실패해도 프로필은 남고 상태는 0이다. D: 소유자가 실제로 로그인 |
| FR-023 | T | 3, 4, 5단계에서 강제로 실패: 프로필 디렉터리와 런처가 없고, 상태 1 |
| FR-024 | T | 메타데이터 파일의 키와 값 |
| FR-030 | T | 바뀐 원본이 적용된다. 바뀐 모드가 메타데이터에 기록된다. 빈 모드는 상태 2 |
| FR-031 | T | 교체된 파일과 디렉터리가 백업 디렉터리에 있다. 링크는 백업 없이 교체된다. 원본에 없는 항목은 남는다 |
| FR-032 | T | `sync` 뒤에도 대체 `claude`의 로그인 표시와 `.claude.json`이 그대로다 |
| FR-033 | T | `--plugins`가 없을 때: `plugins` 항목이 그대로고 그 백업도 없다. `--plugins`가 있을 때: FR-015가 적용되고 이전 디렉터리가 백업에 있다. `--plugins`와 `--except plugins`를 함께 주면 상태 2. 메타데이터의 제외 항목에 `plugins`가 있을 때 `--plugins`를 주면 FR-015가 적용되고 메타데이터에서 `plugins`가 빠진다 |
| FR-040, FR-041 | T | 대체 `claude`의 호출과 종료 상태 |
| FR-042 | T, D | 머리글, 줄 순서, 로그인된 프로필·로그아웃된 프로필·메타데이터 없는 프로필의 열 값 |
| FR-043, FR-044 | T | 인자와 `CLAUDE_CONFIG_DIR`이 대체 `claude`에 전달된다. 출력된 경로 |
| FR-045 | T | 없는 프로필로 실행한 명령마다 상태 1 |
| FR-050 | T | 틀린 줄: 아무것도 바뀌지 않고 상태 1. 맞는 줄과 `--yes`: 삭제 |
| FR-051 | T | `auth logout`을 먼저 호출한다. 로그아웃이 실패해도 삭제를 멈추지 않는다. 다른 프로그램의 런처는 남는다 |
| FR-052 | T | 링크 모드 프로필을 삭제한 뒤에도 원본 파일이 남는다. `default`는 거부한다. 메타데이터 파일이 없는 디렉터리는 거부하고 그대로 둔다 |
| FR-060 | T | 각 형식의 출력과 상태 |
| FR-061 | T | 표준 입력으로 준 답: 잘못된 답을 다시 묻는다, 보여 준 명령과 만들어진 프로필, 확인 없이는 변경 없음, 고른 프로필이 대체 `claude`에 전달됨, `remove`의 확인이 남음 |
| NFR-001 | T, D | macOS 15.7.4와 Claude Code 2.1.336에서 시연. T: Ubuntu 24.04, Debian 12, Fedora 41(컨테이너)에서 테스트 통과. D: Ubuntu 24.04와 Claude Code 2.1.340에서 `add`(link, copy), `list`, `run`, `remove` |
| NFR-002 | I, T | 스크립트에 `security` 명령과 `.credentials.json`이 없다. 시험용 서버 정의의 비밀 값이 출력에 없다 |
| NFR-003 | T | `add`, `sync`, `remove` 전후의 원본 체크섬 |
| NFR-004 | I, T | 모든 시험 뒤 시험용 `HOME` 아래에 시작 파일이 없다 |
| NFR-005 | T | 디렉터리 세 개의 모드 |
| NFR-006 | D | 실제 기본 디렉터리로 `add --copy --no-login`을 실행한 시간 |
| NFR-007 | I | `shellcheck` 출력. `/bin/bash`가 스크립트를 실행한다 |
| NFR-008 | T | `HOME`을 임시 디렉터리로 설정하고 시험을 실행한다 |
| NFR-009 | I | 사용자가 준 이름 없이 프로필을 고르는 명령과 코드 경로가 없다 |
| NFR-010 | I, T | `add` 뒤의 메시지 |

## 5. 부록

### 5.1 가정과 의존성

설계는 Claude Code의 아래 동작에 의존한다. "측정"은 2026-12-05에 macOS 15.7.4의 Claude Code 2.1.336으로 한 시험을 뜻한다.

| ID | 동작 | 근거 |
|---|---|---|
| A1 | 설정 디렉터리마다 로그인이 따로 있다. macOS에서는 키체인 항목이 디렉터리에 따라 구분된다. 리눅스에서는 디렉터리 안의 `.credentials.json` 파일이 로그인이다. | 문서에 있음(R2). 측정: 새 디렉터리는 `loggedIn: false`를 보고하고, 기본 디렉터리는 로그인된 채로 있다. 프로필 디렉터리로 `claude auth logout`을 한 뒤에도 기본 디렉터리는 로그인된 채로 있다. |
| A2 | `CLAUDE_CONFIG_DIR`이 설정되어 있으면 `.claude.json`이 그 디렉터리 안에 있다. | 문서에 있음(R3). 측정. |
| A3 | 실제 파일을 가리키는 심볼릭 링크 하나인 `settings.json`에 쓰면, 링크는 유지되고 실제 파일이 바뀐다. | 문서에 없음. `claude plugin disable`로 측정. 링크 두 개가 이어져 있으면 가운데 링크가 없어진다(R7). |
| A4 | `synced`를 빼고 경로를 바꿔서 복사한 `plugins` 디렉터리는 마켓플레이스에서 온 플러그인을 보여 준다. | 문서에 없음. 로그인하지 않은 프로필에서 측정: 기본 디렉터리의 플러그인 31개 가운데 26개가 같은 상태로 있고 오류는 없다. 없는 5개는 `@synced` 종류 3개와 `@builtin` 종류 2개다. `@builtin` 2개가 없는 원인은 확인하지 않았다. |
| A5 | `claude auth status --json`은 `loggedIn`, `email`, `subscriptionType`을 준다. 디렉터리가 로그인되어 있지 않으면 종료 상태가 1이다. | 일부가 문서에 있음(R2). 측정. |
| A6 | `claude mcp add-json --scope user <name> -`는 표준 입력에서 정의를 읽는다. Claude Code는 Claude Code 세션 안에서 이 호출을 거부한다. | 명령은 문서에 있음(R6). 거부는 측정했다. 세션 밖에서 성공하는 호출은 측정하지 않았다. |
| A7 | `ANTHROPIC_API_KEY`, `ANTHROPIC_AUTH_TOKEN`, `apiKeyHelper`, `CLAUDE_CODE_OAUTH_TOKEN`은 저장된 로그인보다 우선한다. | 문서에 있음(R2). |

Claude Code가 업데이트되어 A3이나 A4가 바뀌면, `--copy`나 `--except plugins`를 쓰고 이 문서를 고친다.

### 5.2 약어

| 용어 | 뜻 |
|---|---|
| APFS | Apple File System |
| MCP | Model Context Protocol |
| SRS | 소프트웨어 요구사항 명세서(Software requirements specification) |
| WSL | Windows Subsystem for Linux |
