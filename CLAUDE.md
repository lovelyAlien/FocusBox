@AGENTS.md

# Claude 작업 안내

ReadingLine은 단일 Swift 파일로 동작하는 macOS 메뉴 막대 앱이다. 위에서 참조한 `AGENTS.md`에 코드 구조, 로컬 빌드, 수동 검증, 배포 절차가 있다.

변경을 시작할 때는 `ReadingLine.swift`에서 관련 메뉴 동작과 오버레이 업데이트 흐름을 먼저 확인한다. 서명된 기존 배포물에 손대지 않고 임시 복사본에서 빌드와 검증을 수행한다.
