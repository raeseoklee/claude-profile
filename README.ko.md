# claude-profile

`claude-profile`은 컴퓨터 한 대(macOS, 리눅스, 윈도우)에서 Claude Code 계정 여러 개를 로그인된 채로 유지한다.
계정마다 설정 디렉터리와 전용 명령(예: `claude-work`)이 따로 생긴다.

영어판: [README.md](README.md)

> 이 도구는 비공식 커뮤니티 도구다. Anthropic이 만들거나 지원하거나 보증하지 않는다. Claude와 Claude Code는 Anthropic의 상표다.

Claude Code는 설정 디렉터리 하나에 로그인 하나를 보관한다. 계정을 여러 개 쓰는 공식 방법은 `CLAUDE_CONFIG_DIR` 환경 변수다([Claude Code 문서](https://code.claude.com/docs/en/authentication)). 이 도구는 준비 단계를 대신 처리한다. 디렉터리를 만들고, 설정을 공유하거나 복제하고, 명령을 만들고, 로그인을 시작한다.

## 요구 사항

모든 시스템: Claude Code 2.1.336 이상(`PATH`에 `claude`가 있어야 한다).

| 시스템 | 요구 사항 |
|---|---|
| macOS | macOS 15. Bash 3.2와 `/usr/bin/jq`가 들어 있다. |
| 리눅스 | Bash 4 이상, GNU coreutils, `jq` 1.6 이상(예: `sudo apt install jq`) |
| 윈도우 | Windows PowerShell 5.1(Windows 10, 11에 들어 있다) 또는 PowerShell 7. `jq`는 필요 없다. 파일의 link 모드에는 개발자 모드나 관리자 권한이 필요하다. 설치는 [윈도우](#윈도우)를 참고한다. |

## 설치

```sh
ln -s "$PWD/bin/claude-profile" ~/.local/bin/claude-profile
```

`~/.local/bin`이 `PATH`에 있어야 한다. 리눅스에서도 같은 명령을 쓴다.

## 빠른 시작

```sh
claude-profile add work      # 프로필을 만들고, 설정을 공유하고, 로그인한다
claude-work                  # 두 번째 계정으로 Claude Code를 시작한다
claude                       # 첫 번째 계정은 전과 같다
claude-profile list          # 모든 프로필과 로그인된 계정을 보여 준다
```

![claude-profile list](docs/images/list.png)

터미널에서 명령 없이 `claude-profile`만 실행하면 메뉴가 나온다. 할 일, 프로필 이름, 모드, 원본 등을 한 단계씩 묻고, 실행 전에 만들어진 명령을 보여 준다.

![메뉴로 프로필을 한 단계씩 추가한다](docs/images/menu.gif)

## 명령

| 명령 | 기능 |
|---|---|
| `add <name> [옵션]` | 프로필을 만들고, 설정을 적용하고, 런처 `claude-<name>`을 만들고, 로그인을 시작한다 |
| `sync <name> [옵션]` | 원본의 설정을 다시 적용한다. 교체된 파일은 백업 디렉터리로 옮긴다. |
| `list` | 모든 프로필의 모드, 원본, 로그인된 계정, 요금제, 런처를 보여 준다 |
| `login <name> [-- 옵션]` | 로그인한다. `--` 뒤의 옵션은 `claude auth login`에 넘긴다. |
| `logout <name>` | 로그아웃한다 |
| `run <name> [인자]` | 런처 없이 프로필로 Claude Code를 시작한다 |
| `path <name>` | 설정 디렉터리를 출력한다 |
| `remove <name> [--yes]` | 로그아웃하고, 런처와 프로필을 삭제한다 |
| `menu` | 명령과 값을 한 단계씩 묻는다(터미널에서 명령 없이 실행해도 같다) |
| `help`, `version` | 사용법이나 버전을 보여 준다 |

`add`의 옵션:

| 옵션 | 기능 |
|---|---|
| `--link` | 심볼릭 링크로 설정을 공유한다. 기본값이다. |
| `--copy` | 설정을 복제한다. 프로필에 독립된 복사본이 생긴다. |
| `--empty` | 설정을 적용하지 않는다. |
| `--from <profile>` | 이 프로필에서 설정을 가져온다. 기본값은 `default`(`~/.claude`)다. |
| `--except <item>[,<item>...]` | 이 항목은 적용하지 않는다. 예: `--except plugins`. |
| `--with-mcp` | 원본의 사용자 범위 MCP 서버를 프로필에 추가한다. |
| `--no-login` | 로그인을 시작하지 않는다. |
| `--email <address>` | 로그인 페이지에 이 주소를 미리 채운다. |

`sync`는 `--link`, `--copy`, `--from`, `--except`, `--plugins`를 받는다. 옵션이 없으면 마지막 `add`나 `sync`의 값을 쓴다.
`--plugins`를 주지 않으면 `sync`는 프로필의 `plugins` 디렉터리를 변경하지 않는다.
`--except none`은 제외 목록을 비운다.

## 공유와 복제

| | `--link`(기본값) | `--copy` |
|---|---|---|
| 설정 | 한 벌이다. 한 프로필에서 바꾸면 링크한 모든 프로필에 적용된다. | 독립적이다. 원본을 다시 적용하려면 `sync`를 쓴다. |
| 이럴 때 쓴다 | 계정들이 같은 모델, 권한, 플러그인을 쓴다. | 계정마다 설정이 달라야 한다. |

설정으로 취급하는 항목은 `settings.json`, `CLAUDE.md`, `keybindings.json`, `commands`, `skills`, `agents`, `output-styles`, `rules`, `workflows`, `themes`다.

`plugins`는 링크하지 않고 항상 복사한다. 복사본에는 `plugins/synced`가 없다. 이 디렉터리는 claude.ai 계정 하나에 속하기 때문이다. 마켓플레이스에서 온 플러그인은 상태가 그대로다. 같은 APFS 볼륨(macOS)이나 Btrfs, XFS(리눅스)에서는 복제 복사가 된다. 1.1 GB에 3.9초가 걸렸고 디스크 공간을 거의 더 쓰지 않는다.

## 분리되는 것

도구는 아래 항목을 복사하지도 링크하지도 않는다. 프로필마다 따로 있다.

- 로그인(macOS: 키체인 항목, 리눅스: 프로필 디렉터리의 `.credentials.json`)
- `.claude.json`(계정 정보, 프로젝트 신뢰 결정, MCP 서버)
- 대화 기록과 자동 메모리(`projects`, `history.jsonl`)
- 조직 정책 캐시(`remote-settings.json`, `policy-limits.json`)

MCP 서버는 `--with-mcp`를 줄 때만 복사한다. MCP 서버는 회사 데이터를 읽을 수 있다. `--with-mcp`를 쓰기 전에, 두 번째 계정이 그 데이터를 봐도 되는지 확인한다.

`--with-mcp`는 Claude Code 세션 안에서는 동작하지 않는다. Claude Code가 그 호출을 거부한다. `claude-profile add ... --with-mcp`는 터미널에서 실행한다.

## 참고

- **주의:** `remove`는 프로필의 대화 기록과 메모리를 삭제한다. 도구는 먼저 프로필 이름을 입력하라고 요청한다. `remove`는 이 도구가 만든 디렉터리만 삭제한다.
- 복사 모드에서 복사한 디렉터리 안의 심볼릭 링크는 링크로 남는다. 그 링크의 대상은 프로필들이 계속 같이 쓴다.
- 링크 모드에서는 공유 파일을 다른 파일을 가리키는 링크로 바꾸지 않는다. Claude Code는 `settings.json`을 쓸 때 링크를 하나만 푼다.
- `ANTHROPIC_API_KEY`, `ANTHROPIC_AUTH_TOKEN`, `CLAUDE_CODE_OAUTH_TOKEN` 가운데 하나가 설정되어 있으면, 그 값이 모든 프로필의 로그인보다 우선한다. 도구가 경고를 출력한다.
- 훅 스크립트와 상태 줄 명령에 `~/.claude/...`가 들어 있으면 계속 기본 디렉터리를 쓴다.
- API 키 없이 한 Claude Console 로그인 두 개는 분리되지 않는다. Claude Code가 이 로그인을 설정 디렉터리 밖에 저장한다.
- 새 프로필을 처음 대화형으로 시작하면 Claude Code의 초기 설정 화면이 나온다.
- 도구는 계정을 자동으로 고르거나 바꾸지 않는다. 실행하는 명령이나 메뉴의 번호로 계정을 고른다.
- Claude 데스크톱 앱과 IDE 확장은 기본 디렉터리를 쓴다.

## 경로

| 경로 | 기본값 | 환경 변수 |
|---|---|---|
| 프로필 | `~/.claude-profiles/<name>` | `CLAUDE_PROFILE_HOME` |
| 기본 디렉터리 | `~/.claude` | `CLAUDE_PROFILE_BASE` |
| 런처 | `~/.local/bin/claude-<name>` | `CLAUDE_PROFILE_BIN` |

윈도우에서 `~`는 `%USERPROFILE%`이고 런처는 `claude-<name>.cmd`다.

## 시험

```sh
/bin/bash tests/run-tests.sh
```

시험은 임시 디렉터리와 대체 `claude` 프로그램을 쓴다. 사용자의 계정은 쓰지 않는다.

스크린샷은 `docs/demo`에서 대체 `claude`로 만든다. 실제 계정은 쓰지 않는다: `vhs docs/demo/menu.tape`, `vhs docs/demo/list.tape`([vhs](https://github.com/charmbracelet/vhs)).

윈도우판은 테스트가 따로 있다: `pwsh -NoProfile -File tests/run-tests.ps1`

## 윈도우

`bin/claude-profile.ps1`은 Windows PowerShell 5.1과 PowerShell 7용으로 만든 같은 도구다. 명령, 옵션, 메뉴, 메시지가 같다. `bin/claude-profile.cmd`가 있어서 cmd.exe와 PowerShell에서 `claude-profile`로 실행할 수 있다.

설치(PowerShell):

```powershell
$bin = "$env:USERPROFILE\.local\bin"
New-Item -ItemType Directory -Force $bin | Out-Null
Copy-Item bin\claude-profile.ps1, bin\claude-profile.cmd $bin
```

`%USERPROFILE%\.local\bin`은 Claude Code 설치 프로그램이 `claude.exe`를 넣는 폴더라서 보통 이미 `PATH`에 있다.

macOS, 리눅스와 다른 점:

- 런처는 `claude-<name>.cmd`다.
- `jq`가 필요 없다.
- link 모드: 심볼릭 링크를 만들 수 없으면 디렉터리는 정션으로 연결한다. 파일은 심볼릭 링크가 필요하고, 개발자 모드(설정 > 시스템 > 개발자용)나 관리자 권한이 있어야 한다. 없으면 `add`가 멈추고 만든 것을 지운다. 이때는 `--copy`를 쓴다.
- 복사는 일반 복사다. 복제 단계가 없다.
- 로그인은 리눅스처럼 프로필 디렉터리의 `.credentials.json`이다.

윈도우판은 macOS의 `pwsh`로 시험했다(`pwsh -NoProfile -File tests/run-tests.ps1`). 아직 윈도우에서 실행하지 않았다. 정션, 심볼릭 링크, `.cmd` 런처, Windows PowerShell 5.1은 윈도우 컴퓨터에서 확인해야 한다.

## 문서

- [요구사항 명세서](docs/requirements.ko.md) ([영어판](docs/requirements.md))

## 라이선스

[MIT](LICENSE)
