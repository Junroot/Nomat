# Tasks

작업 표시: **[코드]** 저장소에서 끝나는 작업, **[서버]** 맥 미니나 EC2에서 실행하는 작업, **[사용자]** 계정 로그인이나 기기 조작이 필요해 사용자가 직접 하는 작업.

## Global Constraints

- 작업 브랜치는 최신 `origin/develop`에서 만든다. 커밋 메시지는 한국어 Conventional Commits를 쓴다.
- 백엔드는 Kotlin 1.9.10, Spring Boot 3.4.8, JVM 17이다. 이 change는 백엔드 소스를 바꾸지 않고 `application.yml`의 dev 프로파일 값만 바꾼다. `local`·`test` 프로파일은 건드리지 않는다.
- 셸 스크립트는 macOS 기본 bash 3.2와 BSD 도구에서 동작해야 한다(연관 배열, `mapfile`, GNU 전용 옵션 금지). 모두 `set -euo pipefail`로 시작하고 `shellcheck`를 통과해야 한다.
- 스크립트 테스트는 `infra/test/*_test.sh`에 두고, `PATH` 앞에 가짜 `docker`를 놓아 실제 Docker 없이 실행한다.
- 두 스택 파일에 `ports:`를 쓰지 않는다. 이미지 태그에 `latest`를 쓰지 않는다.
- Swarm config 파일을 고치면 compose의 config 키 번호를 올린다.
- 비밀값은 `~/nomat/.env`와 GitHub Secrets에만 둔다. 저장소, 로그, 명령 인자에 남기지 않는다.
- EC2, 네임서버, develop 병합, 데이터 삭제처럼 되돌리기 어려운 작업은 실행 직전에 사용자 확인을 받는다.

## 1. infra: 스택과 관측 설정

- [x] 1.1 [코드] `infra/data/compose.yml`을 Swarm 스택으로 다시 쓴다: `db`·`elasticsearch`·`redis`, `endpoint_mode: dnsrr`, 이름 고정 볼륨 3개, healthcheck, `stop_grace_period: 60s`, `condition: any`, `stop-first`, ES의 `-XX:UseSVE=0`, config `elasticsearch_yml-1`, 외부 네트워크 `nomat-data`. Alloy·node-exporter와 `infra/data/alloy-config.alloy`는 지운다. `docker stack config -c infra/data/compose.yml`이 성공하고 출력에 `ports:`가 없는지 확인 (implements: D1, D2, D5, D9, D10)
- [x] 1.2 [코드] `infra/app/compose.yml` 수정: `cloudflared` 서비스와 `edge` 네트워크 추가, spring-app을 `nomat-data`에도 연결, nginx의 `ports` 제거, `${NOMAT_TAG:?}`, `max_attempts` 제거와 `delay: 10s`, 메모리 한도 2GB와 `MaxRAMPercentage=50`, node-exporter `v1.9.1`과 `nomat-metrics` 볼륨(읽기 전용 아님), config 키 `nginx_conf-6`·`alloy_config-4`. `NOMAT_TAG` 없이 `docker stack config`가 실패하고, 있으면 성공하며 `ports:`가 없는지 확인 (implements: D1, D2, D7, D9, D10, D11)
- [x] 1.3 [코드] `infra/app/nginx.conf`의 `server_name`을 `api-dev.nomat.live`로 바꾸고, 가짜 upstream 호스트를 준 `nginx:alpine` 컨테이너에서 `nginx -t` 통과 확인 (implements: D3)
- [x] 1.4 [코드] `infra/app/alloy-config.alloy` 수정: `node`·`instance`를 `mac-mini`로, `app` 라벨을 `com.docker.stack.namespace`에서 가져오고 `nomat-(back|data)` 외 컨테이너는 버림, cloudflared scrape와 allow-list. `grafana/alloy:v1.10.0`의 `fmt`로 문법을 확인하고 `swarm-config-checker` 에이전트로 1.1~1.4를 점검 (implements: D11)

## 2. infra: 배포 스크립트

- [x] 2.1 [코드] `infra/app/deploy.sh [IMAGE_TAG]`를 만든다: `.env` 읽기, 태그 결정, `docker stack deploy --prune -c compose.yml nomat-back`, D7의 상태 표에 따른 판정. `infra/test/deploy_test.sh`로 다음을 확인: 인자 없으면 실행 중인 태그 유지, 서비스도 인자도 없으면 실패, 이번 롤백이면 실패, 과거 `rollback_completed`가 남아 있거나 상태가 비면 성공, 옛 태스크가 2/2로 보이는 순간을 성공으로 보지 않음, 시간 초과면 실패 (implements: D7; pins: RF1)
- [x] 2.2 [코드] `infra/test/env_test.sh`로 `.env` 값의 공백, `$`, `#`, `&`, `"`가 `deploy.sh`의 환경을 거쳐 `docker stack config` 출력까지 한 번만 치환되어 그대로 전달되는지 확인 (implements: D7; pins: RF4)
- [x] 2.3 [코드] `infra/app/ci-entrypoint.sh`를 만든다: `ping`, 빈 값, 40자리 SHA만 허용하고 저장소를 `origin/develop`으로 맞춘 뒤 `deploy.sh`를 `exec`. `infra/test/ci_entrypoint_test.sh`로 `latest`, `; rm -rf ~`, 인자 여러 개, 39자리·대문자 SHA가 거부되고 `git`과 `docker`가 호출되지 않는지 확인 (implements: D6; pins: RF2)
- [x] 2.4 [코드] `infra/data/deploy.sh`(데이터 스택 배포)와 `infra/data/reindex-playlist.sh`를 만든다. 로컬에서 MySQL 8.0.39와 `elasticsearch-nori:9.0.4` 컨테이너로 한글·따옴표·줄바꿈·이모지가 든 플레이리스트를 색인해 문서 수와 검색 결과를 확인하고, 인덱스가 없으면 실패하는지 확인 (implements: D7, D13)

## 3. infra: 백업

- [x] 3.1 [코드] `infra/backup/backup-mysql.sh`를 D12대로 만든다. `infra/test/backup_test.sh`로 다음을 확인: 04:00 이전에는 실행하지 않음, 낮에 켜진 뒤 여러 번 실행해도 하루 한 번만 백업, 덤프가 중간에 끊기면 업로드도 성공 기록도 하지 않음, 오래된 잠금은 버림 (implements: D12; pins: RF3)
- [x] 3.2 [코드] 같은 테스트에 원격 크기가 로컬과 다른 경우를 더해, 원격 파일 삭제가 호출되고 `last-backup`과 지표가 갱신되지 않으며 0이 아닌 코드로 끝나는지 확인 (implements: D12; pins: RF5)
- [x] 3.3 [코드] `infra/backup/live.nomat.backup.plist`와 `install.sh`를 만들고, 임시 HOME에 설치한 plist가 `plutil -lint`를 통과하고 홈 경로가 채워졌는지 확인 (implements: D12)

## 4. infra: CI 워크플로와 문서

- [x] 4.1 [코드] `back-push-develop.yml` 수정: `ubuntu-24.04-arm`, `platforms: linux/arm64`, SHA 태그만 푸시, 워크플로 그룹 `back-push-develop`(`queue: max`), 별도 `deploy` 잡(그룹 `deploy-mac-mini`, Tailscale 접속, 호스트 키 검증, develop이면 SHA·아니면 `ping`). `actionlint` 통과와 인라인 배포 스크립트가 없는지 확인(`actionlint`가 `queue`를 모르면 그 경고만 예외로 기록) (implements: D5, D6, D8)
- [x] 4.2 [코드] `infra-push-develop.yml`을 같은 `deploy` 잡 구조로 바꾼다(develop이면 인자 없이, 아니면 `ping`). `actionlint`로 확인 (implements: D6, D8)
- [x] 4.3 [코드] `infra/.env.example`과 `infra/runbook/mac-mini.md`를 쓴다. 런북에는 초기 설정, DNS 이전, 리허설, 전환, 되돌리기 두 경우, 백업 복원, DB 접속, 계획된 재시작 순서, 유령 방 정리 SQL, 도난 시 폐기할 토큰, AWS 정리 순서와 삭제 조건을 담는다. `.env.example`의 키가 두 compose와 백업 스크립트가 쓰는 변수와 일치하는지 비교해 확인 (implements: D4, D10, D13, D14, D15)
- [x] 4.4 [코드] `CLAUDE.md`, `infra/CLAUDE.md`, `openspec/config.yaml`, `infra/grafana/README.md`의 EC2·두 노드·옛 주소 설명을 고치고, `git grep -nE 'EC2|api\.dev\.nomat'` 결과에 런북, `front-legacy`, openspec 문서 외의 항목이 없는지 확인(5.1, 6.1과 함께 최종 확인) (implements: D15)

## 5. back: 주소와 쿠키 도메인

- [x] 5.1 [코드] `application.yml` dev 프로파일의 `redirect-uri`를 `https://api-dev.nomat.live/login/oauth2/code/discord`로, `jwt.domain`을 `nomat.live`로 바꾼다. `git diff`에 이 두 값만 있고 `app.cors.origins`는 그대로인지 확인 (implements: D3)
- [x] 5.2 [코드] `docker build --platform linux/arm64 back`으로 이미지를 만들어 아키텍처가 `arm64`이고 `java -version`과 `curl`이 동작하는지 확인 (implements: D5)
- [x] 5.3 [코드] `cd back && ./gradlew test`와 `./gradlew detekt`를 실행해 테스트가 모두 통과하는지 확인 (implements: none)

## 6. front: API 주소

- [x] 6.1 [코드] `front/.env.development`와 `front/CLAUDE.md`의 주소를 `https://api-dev.nomat.live`로 바꾸고, `npm run build -- --mode development` 결과물에 새 주소만 있는지 `grep`으로 확인 (implements: D3)
- [x] 6.2 [코드] `cd front && npm run typecheck`와 `npm run build`가 성공하는지 확인 (implements: none)

## 7. infra: 맥 미니와 외부 계정 준비 (EC2 서비스는 계속 운영)

- [x] 7.1 [사용자] macOS 설정: FileVault 끄기, 자동 로그인, 즉시 화면 잠금, 자동 업데이트 설치 끄기, `sudo pmset -a autorestart 1 sleep 0`, SSH 공개키 전용. `fdesetup status`가 Off, `pmset -g`의 `autorestart`가 1이고, 비밀번호 SSH 접속이 거부되는지 확인 (implements: D6, D9)
- [x] 7.2 [사용자] Docker Desktop: 메모리 16GB, 디스크 128GB, Resource Saver 끄기, 로그인 시 실행, 자동 업데이트 끄기. Tailscale도 로그인 시 실행. `docker info`의 메모리가 약 16GB인지 확인 (implements: D9)
- [x] 7.3 [사용자] Tailscale: D6의 접근 정책 적용, 맥 미니에 `tag:server`와 키 만료 해제, CI용 OAuth 클라이언트 생성. 맥북에서 Tailscale을 켜고 SSH로 맥 미니에 접속되는지 확인 (implements: D6)
- [x] 7.4 [서버] `~/nomat` 폴더, 저장소 clone(작업 브랜치), `docker-config`, 볼륨 `nomat-metrics`, Swarm 초기화(`127.0.0.1`), 네트워크 `nomat-data` 생성. `docker info`의 Swarm이 active이고 네트워크가 attachable overlay인지 확인 (implements: D1, D9, D15)
- [x] 7.5 [사용자] Route53 레코드 전체를 내보내고 Cloudflare 영역에 DNS only로 등록해 대조한 뒤, DS 레코드가 없음을 확인하고 네임서버를 바꾼다. `dig NS`가 Cloudflare를 가리키고, 전후로 `https://dev.nomat.live`와 `https://api.dev.nomat.live/info`가 정상인지 확인 (implements: D4)
- [x] 7.6 [사용자] Cloudflare 터널(`api-dev.nomat.live` → `http://nginx:80`), 영역 설정(Always Use HTTPS, TLS 1.2, WebSockets, Bot Fight Mode 끄기), 비공개 R2 버킷 `nomat-backup`과 버킷 전용 토큰, 30일 수명 주기 규칙을 만든다. 인증 없는 R2 요청이 거부되는지 확인 (implements: D2, D4, D12)
- [x] 7.7 [사용자] Discord에 새 리다이렉트 URI를 추가하고(옛 URI 유지), GitHub Secrets 6개와 맥 미니의 `~/nomat/.env`(권한 600), 배포 키의 `authorized_keys` 항목을 등록한다. `gh secret list`에 6개가 보이고, 배포 키로 `ping`은 되지만 `whoami`는 거부되는지 확인 (implements: D3, D6, D15)

## 8. infra: 리허설

- [x] 8.1 [서버] 작업 브랜치에서 두 워크플로를 수동 실행해 arm64 이미지가 푸시되고 `latest`는 바뀌지 않았으며, CI의 `ping` 접속이 성공하는지 확인. 같은 러너에서 맥 미니의 22 이외 포트 접속이 막히는지도 확인 (implements: D5, D6)
- [x] 8.2 [서버] EC2 온라인 덤프를 맥 미니에 복원하고 방 테이블을 비운 뒤, 두 스택을 띄우고 다시 색인한다. 모든 서비스가 목표 수로 실행되고 ES와 앱에 SIGILL이 없으며, `playlist-v2` 문서 수가 `playlist` 행 수와 같고 검색어 5개의 결과가 EC2와 같은지 확인. 걸린 시간을 기록 (implements: D1, D5, D10, D13)
- [x] 8.3 [서버] 공개 경로 확인: `/info` 200, HTTP → HTTPS 이동, `/health`·`/prometheus` 비공개, Discord 로그인 후 `/players/me` 200, 다른 origin의 CORS 거부, `wss` 연결의 5분 유휴 유지. 집 네트워크의 다른 기기에서 스펙의 포트 9개가 모두 닫혀 있는지 확인 (implements: D2, D3)
- [x] 8.4 [서버] 배포 스크립트 확인: 같은 태그로 다시 배포하면 성공, 존재하지 않는 태그로 배포하면 실패하면서 기존 버전이 계속 응답, 앱 배포 중 데이터 컨테이너의 시작 시각이 그대로인지 확인 (implements: D1, D7)
- [x] 8.5 [서버] 백업을 설치·실행해 R2에 파일이 생기는지, 그 파일을 빈 MySQL 8.0.39에 복원해 앱이 스키마 검증을 통과하는지 확인. 첫 백업 크기 × 30이 10GB 이내인지 기록 (implements: D12, D13)
- [x] 8.6 [서버] 재부팅 복구 확인: `sudo shutdown -r now` 뒤 아무 조작 없이 10분 안에 `/info`가 200을 반환하고 모든 서비스가 실행되는지 시간을 재서 기록. 앱을 0개로 줄이고 전원 차단도 한 번 시험. 데이터 행 수가 그대로인지 확인 (implements: D9, D10)
- [x] 8.7 [사용자] Grafana에서 D11의 규칙 2개를 고치고 패널·규칙 2개를 추가한 뒤 `infra/grafana/`에 다시 내보내고 README 카탈로그를 갱신한다. cloudflared를 0개로 줄여 critical 알림이 오는지, 정상 상태에서 "Filesystem in ReadOnly" 알림이 울리지 않는지, 한 `requestId`의 로그가 한 건만 조회되는지, `{app="nomat-data"}`가 데이터 서비스 로그만 반환하는지 확인 (implements: D11)

## 9. infra: 전환

- [x] 9.1 [서버] 사용자 확인을 받고 최신 `develop`을 브랜치에 합쳐 이미지를 다시 빌드한 뒤 두 스택과 리허설 데이터를 지운다. EC2의 `event_publication`이 비었는지 확인하고 spring-app을 0개로 줄여, `api.dev`가 더는 쓰기를 받지 않는지 확인 (implements: D13)
- [x] 9.2 [서버] 최종 덤프를 복원해 모든 테이블의 행 수와 `CHECKSUM TABLE`이 EC2와 같은지 비교표로 남긴다. 방 테이블을 비우고 앱을 띄워 다시 색인한 뒤 로그인·검색·방 생성을 확인. 하나라도 실패하면 런북의 "병합 전 되돌리기"를 실행 (implements: D13)
- [x] 9.3 [서버] 사용자 확인을 받고 PR을 develop에 병합한다. 백엔드와 인프라 배포가 차례로 성공하고 `/info`의 `build.commit`이 병합 커밋과 같은지 확인 (implements: D6, D7, D8)
- [x] 9.4 [사용자] `https://dev.nomat.live`에서 옛 쿠키 상태의 재로그인, 플레이리스트 조회·검색·수정, 방 입장·채팅·게임 진행, `GET /rooms`에 옛 방이 없음을 확인한다. 탄력적 IP 여부에 따라 EC2를 중지하거나 앱만 0개로 둔다 (implements: D3, D13, D14)

## Workflow follow-up

- 전환 다음 날 R2 백업과 Grafana 알림 상태를 확인한다.
- 전환 14일 뒤 D14의 삭제 조건을 확인하고, 사용자의 명시적 승인을 받아 런북 순서대로 AWS 리소스, Cloudflare의 `api.dev` 레코드, Discord의 옛 URI, `EC2_*` 시크릿을 지운다. 도메인 등록은 지우지 않는다.
- 유령 방 자동 정리를 별도 change로 제안한다.
