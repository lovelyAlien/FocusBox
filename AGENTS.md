# ReadingLine

ReadingLine은 마우스 커서 높이에 읽기 가이드를 표시하는 macOS 메뉴 막대 앱이다. Apple Silicon과 macOS 12 이상을 대상으로 한다.

## 구조

- `ReadingLine.swift`는 AppKit 진입점과 메뉴, 오버레이, Carbon 전역 단축키를 구현한다.
- `ReadingLine.app/Contents/Info.plist`는 번들 ID(`local.readingline.guide`), 버전, 메뉴 막대 앱 설정을 정의한다.
- `ReadingLine.app/Contents/Resources/ReadingLine.icns`는 앱 아이콘이다. 메뉴 막대 아이콘은 Swift 코드에서 그린다.

## 로컬 빌드

프로젝트 폴더에서 실행한다. 검증용 앱은 임시 폴더에 생성된다.

```zsh
build_dir=$(mktemp -d)
ditto ReadingLine.app "$build_dir/ReadingLine.app"
mkdir -p "$build_dir/ReadingLine.app/Contents/MacOS"
swiftc -warnings-as-errors -module-cache-path "$build_dir/ModuleCache" \
  -target arm64-apple-macos12.0 ReadingLine.swift \
  -o "$build_dir/ReadingLine.app/Contents/MacOS/ReadingLine"
plutil -lint "$build_dir/ReadingLine.app/Contents/Info.plist"
codesign --force --sign - "$build_dir/ReadingLine.app"
codesign --verify --strict "$build_dir/ReadingLine.app"
```

실행 검증 시 기존 인스턴스를 종료한 뒤 검증용 앱을 연다. 메뉴 막대 아이콘, 밑줄과 반투명 띠, 커서 양쪽에 표시하는 옵션, 클릭·스크롤 통과, `⌃⌥⌘L` 토글과 `⌃⌥⌘P` 고정을 확인한다. 집중 영역은 `⌃⌥`를 누른 채 드래그한 박스 밖만 블러 처리되는지, 다시 드래그하면 박스가 교체되는지, 블러 농도 슬라이더, 다른 모니터는 그대로인지, 클릭·스크롤 통과와 `Esc` 해제를 확인한다. 가능하면 여러 모니터에서도 확인한다.

## 배포

- Mac App Store에는 App Sandbox를 적용한 앱을 Apple Distribution으로 서명하고 설치 패키지를 Mac Installer Distribution으로 서명한다. 제출용 앱의 `LSApplicationCategoryType`은 `public.app-category.utilities`이며, 새 빌드에는 새 `CFBundleVersion`을 사용한다.
- GitHub Releases용 앱은 Developer ID Application으로 타임스탬프와 Hardened Runtime을 포함해 서명한 뒤 Apple 공증을 거친다. 로컬 검증용 임시 서명과 배포 서명은 별개다.
- 인증서 개인 키, 키체인 암호, API 키는 작업 결과나 저장소에 포함하지 않는다.
