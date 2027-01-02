# 맥 미니 운영 런북

서버(맥 미니)의 초기 설정부터 EC2에서의 전환, 되돌리기, 평소 운영 절차를 담는다. 설계 배경은 openspec change `migrate-server-to-mac-mini`의 `design.md`를 본다.

- 표시가 없는 명령은 **맥 미니의 터미널**에서 실행한다. 맥북이나 EC2에서 실행하는 명령은 따로 적었다.
- **터미널을 열면 먼저 `bash`를 실행한다.** macOS 기본 셸인 zsh는 붙여 넣은 명령의 `#` 주석을 명령으로 해석한다. 맥북에서도 같다.
- `<...>`는 실제 값으로 바꾼다. 비밀값은 명령에 직접 쓰지 않는다.
- ⚠️ 표시는 되돌리기 어려운 작업이다. 실행 직전에 대상과 상태를 다시 확인한다.

| 상황 | 볼 곳 |
|---|---|
| 서버를 처음 만들거나 새 Mac으로 바꿈 | [초기 설정](#1-초기-설정) |
| EC2에서 옮겨 옴 | [DNS 이전](#2-dns-이전) → [리허설](#3-리허설) → [전환](#4-전환) |
| 전환이 잘못됨 | [병합 전 되돌리기](#5-병합-전-되돌리기), [병합 후 되돌리기](#6-병합-후-되돌리기) |
| `api-dev.nomat.live`가 응답하지 않음 | [공개 주소가 응답하지 않을 때](#13-공개-주소가-응답하지-않을-때) |
| macOS·Docker를 업데이트하거나 재부팅 | [계획된 재시작](#7-계획된-재시작) |
| 데이터를 되살림 | [백업 복원](#8-백업-복원) |
| DB를 직접 봄 | [DB 접속](#9-db-접속) |
| 아무도 없는 방이 목록에 남음 | [유령 방 정리](#10-유령-방-정리) |
| 맥 미니를 도난당함 | [도난 대응](#11-도난-대응) |

자주 쓰는 확인 명령:

```bash
docker stack services nomat-back; docker stack services nomat-data
docker service ps nomat-back_spring-app --no-trunc | head      # 기동 실패 원인
docker service logs --tail 100 nomat-back_spring-app
curl -s https://api-dev.nomat.live/info
tail ~/nomat/logs/backup.log
```

이 문서의 명령은 다음 함수를 쓴다. 터미널을 새로 열 때마다 먼저 붙여 넣는다.

```bash
db() { docker ps -q --filter label=com.docker.swarm.service.name=nomat-data_db; }
# SQL은 표준 입력으로 준다. 비밀번호는 컨테이너 안의 값을 쓴다.
sql() { docker exec -i "$(db)" sh -c 'MYSQL_PWD="$MYSQL_ROOT_PASSWORD" exec mysql -uroot -h127.0.0.1 --default-character-set=utf8mb4 -N nomat'; }
```

---

## 1. 초기 설정

EC2 서비스에 영향을 주지 않는다.

### 1.1 macOS

1. 시스템 설정 → 개인정보 보호 및 보안 → **FileVault 끄기**. 복호화가 끝나면 `fdesetup status`가 `FileVault is Off.`를 출력한다.
2. 사용자 및 그룹 → **자동 로그인**을 운영 사용자로 켠다.
3. 잠금 화면 → 화면 보호기가 시작되면 **즉시** 암호를 요구하게 한다.
4. 일반 → 소프트웨어 업데이트 → 자동 업데이트에서 **설치**를 모두 끈다.
5. 전원이 돌아오면 켜지고 잠들지 않게 한다.

   ```bash
   sudo pmset -a autorestart 1 sleep 0
   pmset -g | grep -E 'autorestart|^ *sleep'
   ```

6. 일반 → 공유 → **원격 로그인**을 켜고, 맥북의 공개키를 `~/.ssh/authorized_keys`에 넣는다. 공개키로 접속되는 것을 **확인한 뒤** 비밀번호 로그인을 막는다.

   ```bash
   sudo tee /etc/ssh/sshd_config.d/010-nomat.conf <<'EOF'
   PasswordAuthentication no
   KbdInteractiveAuthentication no
   EOF
   sudo sshd -T | grep -E '^(passwordauthentication|kbdinteractiveauthentication)'   # 둘 다 no
   ```

   맥북에서 비밀번호 접속이 거부되는지 본다: `ssh -o PubkeyAuthentication=no <사용자>@<맥 미니>` → `Permission denied (publickey)`

공유기에서는 어떤 포트도 열지 않는다.

### 1.2 Docker Desktop

설정에서 메모리 **16GB**, 디스크 이미지 한도 **128GB**, **Resource Saver 끄기**, **로그인할 때 실행 켜기**, **자동 업데이트 끄기**로 둔다.

```bash
docker info --format '{{.MemTotal}} {{.Architecture}}'    # 약 16GB, aarch64
```

### 1.3 Tailscale

1. 앱에서 **Launch at login**을 켠다.
2. 관리 콘솔 → Access controls를 아래로 바꾼다. 기본값인 "모두 허용" 규칙을 남기면 `tag:ci` 제한이 의미가 없다.

   ```json
   {
     "tagOwners": { "tag:ci": ["autogroup:admin"], "tag:server": ["autogroup:admin"] },
     "acls": [
       { "action": "accept", "src": ["autogroup:member"], "dst": ["*:*"] },
       { "action": "accept", "src": ["tag:ci"], "dst": ["tag:server:22"] }
     ]
   }
   ```

3. Machines에서 맥 미니에 `tag:server`를 붙이고 **키 만료를 끈다**. 만료되면 CI와 원격 접속이 함께 끊긴다.
4. Settings → OAuth clients에서 CI용 클라이언트를 만든다. 권한은 `auth_keys` 쓰기와 `tag:ci`뿐이다.

### 1.4 운영 폴더와 Swarm

```bash
mkdir -p ~/nomat/{docker-config,state,logs}
echo '{}' > ~/nomat/docker-config/config.json      # 키체인을 쓰지 않는 Docker 설정
git clone https://github.com/Junroot/Nomat.git ~/nomat/repo
# 병합 전 리허설이면 여기서 먼저 작업 브랜치로 바꾼다: git -C ~/nomat/repo switch <작업 브랜치>
cp ~/nomat/repo/infra/.env.example ~/nomat/.env && chmod 600 ~/nomat/.env

docker swarm init --advertise-addr 127.0.0.1 --listen-addr 127.0.0.1:2377
docker network create --driver overlay --attachable nomat-data
docker volume create nomat-metrics

docker info --format '{{.Swarm.LocalNodeState}}'                                   # active
docker network inspect nomat-data --format '{{.Driver}} {{.Attachable}}'           # overlay true
```

`~/nomat/.env`를 편집기로 열어 채운다. 새로 만드는 비밀번호는 `openssl rand -hex 24`로 만든다. `DB_ROOT_PASSWORD`에 따옴표나 `#`이 들어 있으면 MySQL 초기화가 중간에 실패하고, 앱 계정이 없는 볼륨이 정상처럼 다시 뜬다(앱 로그에 `Access denied`). 그때는 데이터 스택을 내리고 `nomat-db-data` 볼륨을 지운 뒤 다시 띄운다(아직 데이터가 없을 때만). `ELASTICSEARCH_PASSWORD`는 `ELASTIC_PASSWORD`와 같은 값이다. **값은 작은따옴표로 감싼다.**

`JWT_KEY`는 `openssl rand -base64 48`로 만든다. 비어 있거나 짧으면 앱이 `WeakKeyException`으로 기동과 종료를 반복한다.

배포하기 전에 빈 값이 없는지 본다. 키 이름만 나오며, 아무것도 나오지 않아야 한다.

```bash
grep -E "^[A-Z0-9_]+=('')?$" ~/nomat/.env
```

### 1.5 Cloudflare

1. Networking → Tunnels(예전 메뉴: Zero Trust → Networks → Tunnels)에서 터널을 만들고, 공개 호스트 `api-dev.nomat.live` → `http://nginx:80` 하나만 둔다. (영역이 필요하므로 [DNS 이전](#2-dns-이전) 뒤에 한다.)
   - 설치 화면에서는 **토큰만 복사**해 `.env`의 `CLOUDFLARE_TUNNEL_TOKEN`에 넣는다. 화면의 설치 명령은 실행하지 않는다. `cloudflared`는 앱 스택이 띄운다. 맥 미니에 따로 설치하면 그쪽으로 들어온 요청이 `nginx`를 찾지 못해 502가 난다.
   - 터널을 지우고 다시 만들면 토큰과 `api-dev` DNS 레코드를 **둘 다** 새 터널의 것으로 바꾼다. 확인 방법은 [13](#13-공개-주소가-응답하지-않을-때)에 있다.
2. 영역 설정: Always Use HTTPS **켜기**, 최소 TLS **1.2**, WebSockets **켜기**, Bot Fight Mode **끄기**(CI 확인과 WebSocket을 막을 수 있다).
3. R2에서 비공개 버킷 `nomat-backup`을 만들고, 이 버킷의 **객체 읽기·쓰기**만 가진 API 토큰을 만든다. 값을 `.env`의 `R2_*`에 넣는다.
4. 버킷의 수명 주기 규칙으로 `mysql/`의 객체를 **30일** 뒤 지운다.
5. 인증 없는 요청이 거부되는지 본다: `curl -s -o /dev/null -w '%{http_code}\n' <R2_ENDPOINT>/nomat-backup/` → 4xx

### 1.6 CI 접속

1. 맥북에서 배포 전용 키를 만든다: `ssh-keygen -t ed25519 -N '' -C nomat-ci -f nomat-ci`
2. 맥 미니의 `~/.ssh/authorized_keys`에 한 줄로 추가한다.

   ```
   restrict,command="/Users/<사용자>/nomat/repo/infra/app/ci-entrypoint.sh" ssh-ed25519 AAAA... nomat-ci
   ```

3. 호스트 키 줄을 만든다. 네트워크로 받지 않고 서버의 파일에서 직접 읽는다.

   ```bash
   echo "<MAC_MINI_HOST> $(cut -d' ' -f1,2 /etc/ssh/ssh_host_ed25519_key.pub)"
   ```

4. 맥북에서 GitHub Secrets를 등록한다. 값은 물음에 붙여 넣거나 파일로 준다.

   ```bash
   gh secret set TS_OAUTH_CLIENT_ID
   gh secret set TS_OAUTH_SECRET
   gh secret set MAC_MINI_HOST          # <이름>.<tailnet>.ts.net
   gh secret set MAC_MINI_USER
   gh secret set MAC_MINI_KNOWN_HOSTS   # 3번의 출력
   gh secret set MAC_MINI_SSH_KEY < nomat-ci
   gh secret list
   ```

5. 허용된 명령만 되는지 본 뒤 맥북의 개인키 파일을 지운다.

   ```bash
   ssh -i nomat-ci -o IdentitiesOnly=yes <사용자>@<MAC_MINI_HOST> ping      # Docker ... 응답 확인
   ssh -i nomat-ci -o IdentitiesOnly=yes <사용자>@<MAC_MINI_HOST> whoami    # 허용되지 않은 요청입니다.
   rm nomat-ci
   ```

### 1.7 Discord

개발자 포털 → OAuth2 → Redirects에 `https://api-dev.nomat.live/login/oauth2/code/discord`를 **추가**한다. 옛 URI는 AWS 정리 때까지 남긴다.

---

## 2. DNS 이전

네임서버만 옮긴다. 기존 주소의 동작은 바뀌지 않는다.

1. Route53의 레코드 전체를 내보낸다(맥북).

   ```bash
   aws route53 list-hosted-zones-by-name --dns-name nomat.live
   aws route53 list-resource-record-sets --hosted-zone-id <ZONE_ID> > route53-nomat-live.json
   ```

2. Cloudflare Free 플랜에 `nomat.live` 영역을 만든다. 자동 스캔은 빠뜨리는 레코드가 있으므로 믿지 말고, 내보낸 목록과 **하나씩** 대조한다. 모두 **DNS only**(회색 구름)로 둔다.
   - `dev` → CNAME `nomat.netlify.app`
   - `api.dev` → CNAME `<CloudFront 배포 도메인>` (Route53에서는 별칭 레코드). Proxied로 두면 무료 인증서가 두 단계 하위 도메인을 덮지 못해 `ERR_SSL_VERSION_OR_CIPHER_MISMATCH`가 난다
   - 인증서 검증용 `_...` CNAME 등 나머지도 그대로
3. DNSSEC이 꺼져 있는지 본다: `dig +short DS nomat.live` → 출력 없음. 출력이 있으면 먼저 등록기관에서 끄고 TTL이 지날 때까지 기다린다.
4. 네임서버를 바꾸기 **전에** 새 네임서버의 응답이 기존과 같은지 비교한다.

   ```bash
   for name in dev.nomat.live api.dev.nomat.live; do
     echo "== $name"; dig +short "$name" @<Route53 NS>; echo "--"; dig +short "$name" @<Cloudflare NS>
   done
   ```

5. ⚠️ 등록기관에서 네임서버를 Cloudflare의 것으로 바꾼다. Route53 영역은 지우지 않는다.
6. 확인한다. 문제가 있으면 등록기관에서 네임서버를 Route53의 것으로 되돌린다.

   ```bash
   dig +short NS nomat.live
   curl -sI https://dev.nomat.live | head -1
   curl -s https://api.dev.nomat.live/info
   ```

---

## 3. 리허설

전환 때와 **같은 명령**을 쓰고 걸린 시간을 적어 점검 시간을 정한다. EC2는 계속 서비스한다.

1. GitHub Actions에서 두 develop 워크플로를 **작업 브랜치로** 수동 실행한다. 이미지가 `junroot0909/nomat:<SHA>`(arm64)로 올라가고, 배포 잡의 `ping`이 성공해야 한다. `latest`의 갱신 시각은 그대로여야 한다.
2. [데이터 옮기기](#41-데이터-옮기기)의 1~4를 실행한다. 단, EC2의 앱은 **내리지 않는다**. 쓰기가 계속되므로 체크섬은 조금 다를 수 있다.
3. [앱 띄우기](#42-앱-띄우기)를 실행한다.
4. 확인한다.

   | 항목 | 방법 |
   |---|---|
   | 모든 서비스가 목표 수 | `docker stack services nomat-back; docker stack services nomat-data` |
   | SIGILL 없음 | `docker service logs nomat-data_elasticsearch 2>&1 \| grep -i sigill`, 앱도 같은 방법. 앱에서 나면 `infra/app/compose.yml`의 `JAVA_TOOL_OPTIONS`에 `-XX:UseSVE=0`을 더한다 |
   | 공개 경로 | `curl -s https://api-dev.nomat.live/info` 200, `curl -sI http://api-dev.nomat.live/info` 3xx |
   | 비공개 경로 | `/health`, `/prometheus`가 헬스·메트릭 본문을 돌려주지 않음 |
   | 로그인 | `https://api-dev.nomat.live/oauth2/authorization/discord`로 로그인한 뒤 같은 브라우저에서 `/players/me` 200 |
   | CORS | `curl -sI -H 'Origin: https://evil.example' https://api-dev.nomat.live/players/me \| grep -i access-control` → 출력 없음 |
   | WebSocket | 로그인한 브라우저에서 `wss://api-dev.nomat.live/ws`로 연결해 5분 동안 두고, 끊기지 않고 이후 메시지를 받는지 확인 |
   | 포트 | 집 네트워크의 **다른 기기**에서 `for p in 80 3306 6379 8080 8081 9200 9300 9100 12345; do nc -z -G 2 <맥 미니 LAN IP> $p && echo "열림 $p"; done` → 출력 없음 |
   | 검색 | 한국어 검색어 5개의 결과가 EC2와 같음 |

5. 배포 스크립트를 확인한다.

   ```bash
   cd ~/nomat/repo
   docker ps --filter label=com.docker.stack.namespace=nomat-data --format '{{.Names}} {{.CreatedAt}}'
   infra/app/deploy.sh; echo "종료 코드 $?"                                               # 0
   infra/app/deploy.sh 0000000000000000000000000000000000000000; echo "종료 코드 $?"      # 0이 아님
   curl -s https://api-dev.nomat.live/info                                                # 기존 버전이 응답
   docker ps --filter label=com.docker.stack.namespace=nomat-data --format '{{.Names}} {{.CreatedAt}}'   # 처음과 같음
   ```

6. 백업을 설치하고 확인한다(한국 시각 04:00 이후에 동작한다).

   ```bash
   ~/nomat/repo/infra/backup/install.sh
   tail ~/nomat/logs/backup.log          # "백업 완료: ... (N 바이트)" — N × 30 이 10GB 이내인지 적는다
   ```

   [백업 복원](#8-백업-복원)의 "복원 연습"까지 한 번 해 본다.
7. 재부팅 복구를 확인한다. [계획된 재시작](#7-계획된-재시작)과 달리, 여기서는 아무 준비 없이 재부팅해 스스로 회복하는지를 본다.

   ```bash
   sudo shutdown -r now
   # 맥북에서: 200이 나올 때까지의 시간을 잰다 (10분 이내)
   time (until curl -sf https://api-dev.nomat.live/info >/dev/null; do sleep 5; done)
   ```

   이어서 앱을 0개로 줄이고 전원을 뽑았다 꽂는 시험도 한 번 한다. 데이터 행 수가 그대로인지 본다.
8. Grafana Cloud UI에서 다음을 바꾸고 `infra/grafana/`에 다시 export한다.

   | 대상 | 변경 |
   |---|---|
   | 규칙 "Filesystem Space Available" (critical) | `node="data"` → `node="mac-mini"` |
   | 규칙 "Filesystem Used" (warning) | `node="app"` → `node="mac-mini"` |
   | spring-app 대시보드 stat 패널 + critical 규칙 "Tunnel connections" | `sum(cloudflared_tunnel_ha_connections{job="cloudflared"}) < 1`, 5분, NoData = Alerting |
   | spring-app 대시보드 stat 패널 + warning 규칙 "Backup age" | `time() - max(nomat_backup_last_success_timestamp_seconds) > 93600`, 10분, NoData = Alerting |

   새 규칙은 폴더 `nomat`, 평가 그룹 `nomat-1m`에 둔다. `docker service scale nomat-back_cloudflared=0`으로 critical 알림이 오는지 보고 `=1`로 되돌린다.

---

## 4. 전환

저트래픽 시간대에 한다. **시작부터 병합까지 develop에 다른 것을 병합하지 않는다.**

시작 전에:

1. 최신 develop을 작업 브랜치에 합치고 백엔드 워크플로를 브랜치로 수동 실행해 이미지를 다시 만든다. 합치지 않으면 새 서버의 코드가 복원한 DB 스키마보다 뒤처질 수 있다.
2. 서버 저장소를 그 커밋으로 맞춘다: `git -C ~/nomat/repo pull`
3. 매시간 도는 백업을 멈춘다. 복원 중인 DB가 그날의 정상 백업으로 기록되는 것을 막는다. [앱 띄우기](#42-앱-띄우기)의 마지막에 다시 켠다.

   ```bash
   launchctl bootout gui/$(id -u)/live.nomat.backup
   ```

4. ⚠️ 리허설 데이터를 지운다. **맥 미니에서만** 실행한다.

   ```bash
   docker stack rm nomat-back nomat-data
   docker ps -a --filter label=com.docker.stack.namespace -q | wc -l    # 0이 될 때까지 기다린다
   docker volume rm nomat-db-data nomat-es-data nomat-redis-data
   rm -f ~/nomat/state/last-backup
   ```

   R2의 `mysql/`에 있는 리허설 백업도 지운다.

### 4.1 데이터 옮기기

1. 앱 EC2에서 쓰기를 멈춘다(**리허설에서는 건너뛴다**). 먼저 데이터 EC2에서 미완료 이벤트가 없는지 본다. 남아 있어도 함께 옮겨져 새 서버가 재시도한다.

   ```bash
   # 데이터 EC2
   sudo docker exec db sh -c 'MYSQL_PWD="$MYSQL_ROOT_PASSWORD" mysql -uroot -N nomat -e "SELECT COUNT(*) FROM event_publication WHERE completion_date IS NULL"'
   # ⚠️ 앱 EC2 — 이때부터 서비스가 멈춘다
   sudo docker service scale nomat-back_spring-app=0
   ```

   `https://api.dev.nomat.live/info`가 더는 200을 돌려주지 않는지 확인한다. **데이터 EC2의 컨테이너는 멈추지 않는다.**

2. 맥 미니에서 데이터 스택을 띄우고 셋 다 `1/1`이 될 때까지 기다린다. DB가 초기화를 마치기 전에 복원하면 안 된다.

   ```bash
   cd ~/nomat/repo && infra/data/deploy.sh
   docker stack services nomat-data
   ```

3. 맥북을 거쳐 옮긴다. 덤프 끝에 `-- Dump completed`가 있어야 한다.

   ```bash
   # 맥북
   set -o pipefail
   ssh <데이터 EC2> 'sudo docker exec db sh -c "MYSQL_PWD=\$MYSQL_ROOT_PASSWORD mysqldump -uroot --single-transaction --quick --routines --triggers --events --no-tablespaces --set-gtid-purged=OFF nomat | gzip"' > nomat.sql.gz
   gunzip -c nomat.sql.gz | tail -1
   scp nomat.sql.gz <사용자>@<맥 미니>:nomat/
   # 맥 미니 (맨 위의 db, sql 함수가 필요하다)
   gunzip -c ~/nomat/nomat.sql.gz | sql
   ```

4. **앱을 띄우기 전에** 양쪽을 비교한다. 아래를 두 서버에서 실행해 결과를 파일로 남긴다. EC2에서는 `sql` 대신 `ec2_sql`을 쓴다.

   ```bash
   # 데이터 EC2에서만
   ec2_sql() { sudo docker exec -i db sh -c 'MYSQL_PWD="$MYSQL_ROOT_PASSWORD" exec mysql -uroot -h127.0.0.1 --default-character-set=utf8mb4 -N nomat'; }

   # 두 서버에서 (RUN=sql 또는 RUN=ec2_sql)
   RUN=sql
   tables="$(echo "SELECT table_name FROM information_schema.tables WHERE table_schema='nomat' AND table_type='BASE TABLE' ORDER BY 1" | $RUN)"
   for t in $(echo $tables); do echo "SELECT '$t', COUNT(*) FROM \`$t\`; CHECKSUM TABLE \`$t\`;"; done | $RUN > ~/tables.txt
   ```

   맥북에서 두 파일을 받아 `diff`한다. **차이가 없어야 한다.** 다르면 [병합 전 되돌리기](#5-병합-전-되돌리기)로 간다.

5. ⚠️ 비교가 끝난 뒤 **맥 미니에서만** 방 테이블을 비운다. Redis는 옮기지 않으므로, 방만 남기면 아무도 지울 수 없는 유령 방이 된다.

   ```bash
   echo 'TRUNCATE room; TRUNCATE room_entry; TRUNCATE room_playlist_track; TRUNCATE room_track_additional_title;' | sql
   rm ~/nomat/nomat.sql.gz
   ```

### 4.2 앱 띄우기

1. 브랜치에서 만든 이미지로 첫 배포를 한다. 첫 배포는 태그를 꼭 지정한다.

   ```bash
   cd ~/nomat/repo && infra/app/deploy.sh <브랜치 커밋의 전체 SHA>
   ```

2. 앱이 만든 인덱스에 문서를 채운다. 문서 수가 `playlist` 행 수와 다르면 스크립트가 실패한다.

   ```bash
   infra/data/reindex-playlist.sh
   ```

3. `https://api-dev.nomat.live`에서 로그인, 검색, 방 생성을 확인한다. 확인용 방은 **나가서** 지운다. 하나라도 실패하면 [병합 전 되돌리기](#5-병합-전-되돌리기)로 간다.
4. 백업을 다시 켠다: `~/nomat/repo/infra/backup/install.sh` (리허설에서는 여기서 처음 설치하지 않고 리허설 6번에서 한다)

### 4.3 공개

1. ⚠️ PR을 develop에 병합한다. 프론트가 새 주소로 배포되고 CI가 새 경로로 맥 미니에 배포한다. 두 배포가 차례로 성공하고 `/info`의 `build.commit`이 병합 커밋과 같은지 본다.
2. `https://dev.nomat.live`에서 다시 로그인되는지, 플레이리스트 조회·검색·수정, 방 입장·채팅·게임 진행을 확인한다. 방 목록에 옛 방이 없어야 한다.
3. EC2를 멈춘다. 앱 EC2에 **탄력적 IP가 있는지 먼저 본다.**
   - 있으면 두 대를 모두 **중지**한다(종료가 아니다).
   - 없으면 중지할 때 공인 주소가 바뀌어 CloudFront 오리진과 `EC2_HOST`가 깨진다. 데이터 EC2만 중지하고 앱 EC2는 spring-app을 0개로 둔 채 켜 둔다.
4. 다음 날 R2 백업과 Grafana 알림 상태를 확인한다.

---

## 5. 병합 전 되돌리기

[공개](#43-공개)의 병합 **전**이면 데이터 손실이 없다. EC2의 데이터 서비스는 전환 중에 멈추지 않는다.

1. 데이터 EC2에서 셋이 응답하는지 본다.

   ```bash
   sudo docker ps --format '{{.Names}} {{.Status}}'       # db, elasticsearch, redis
   sudo docker exec redis redis-cli ping
   ```

2. 앱 EC2에서 다시 연다.

   ```bash
   sudo docker service scale nomat-back_spring-app=2
   curl -s https://api.dev.nomat.live/info
   ```

---

## 6. 병합 후 되돌리기

> **2027-01-02 현재 이 절차는 그대로 쓸 수 없다.** `api.dev`가 거치던 CloudFront를 더는 쓰지 않아 옛 주소가 응답하지 않는다. 장애는 맥 미니에서 고치거나 [백업 복원](#8-백업-복원)으로 되살린다. EC2로 돌아가려면 EC2 앞의 공개 HTTPS 경로부터 다시 만들어야 한다.

병합 뒤의 쓰기를 EC2로 함께 옮긴다. EC2 시크릿(`EC2_*`)과 `api.dev` 레코드가 남아 있어야 한다([AWS 정리](#12-aws-정리) 전까지는 남아 있다).

1. EC2를 중지했다면 두 대를 켠다. MySQL과 Redis에는 재시작 정책이 없으므로 직접 띄운다. 앱은 셋이 모두 있어야 기동하고, EC2의 앱 스택은 세 번 실패하면 포기한다.

   ```bash
   # 데이터 EC2
   sudo docker start db redis elasticsearch && sudo docker ps --format '{{.Names}} {{.Status}}'
   # 앱 EC2 — 복원이 끝날 때까지 내려 둔다
   sudo docker service scale nomat-back_spring-app=0
   ```

2. ⚠️ 맥 미니에서 쓰기를 멈추고 덤프한다.

   ```bash
   docker service scale nomat-back_spring-app=0
   set -o pipefail
   docker exec "$(db)" sh -c 'MYSQL_PWD="$MYSQL_ROOT_PASSWORD" exec mysqldump -uroot --single-transaction --quick --routines --triggers --events --no-tablespaces --set-gtid-purged=OFF nomat' | gzip > ~/nomat/rollback.sql.gz
   gunzip -c ~/nomat/rollback.sql.gz | tail -1       # -- Dump completed
   ```

3. ⚠️ 덤프를 맥북을 거쳐 데이터 EC2로 옮긴 뒤, **EC2의** 스키마를 비우고 복원한다. 비우기 전에 EC2의 기존 데이터를 같은 방법으로 한 번 덤프해 둔다.

   ```bash
   # 데이터 EC2 (ec2_sql은 4.1의 4번에 있다)
   echo 'DROP DATABASE nomat; CREATE DATABASE nomat;' | ec2_sql
   gunzip -c rollback.sql.gz | ec2_sql
   ```

   4.1의 4번으로 양쪽을 비교한 뒤, 방 테이블과 Redis를 비운다.

   ```bash
   echo 'TRUNCATE room; TRUNCATE room_entry; TRUNCATE room_playlist_track; TRUNCATE room_track_additional_title;' | ec2_sql
   sudo docker exec redis redis-cli FLUSHALL
   ```

4. 데이터 EC2에서 다시 색인한다. `reindex-playlist.sh`를 복사해 실행한다.

   ```bash
   sudo DB_CONTAINER=db ES_CONTAINER=elasticsearch ./reindex-playlist.sh
   ```

5. 앱 EC2에서 `sudo docker service scale nomat-back_spring-app=2`를 실행하고 `https://api.dev.nomat.live/info`를 확인한다.
6. ⚠️ develop에서 병합 커밋을 되돌린다(revert PR). 프론트와 워크플로가 옛 구성으로 돌아가고, CI가 amd64 이미지를 EC2에 배포한다. 사용자는 한 번 더 로그인한다.

---

## 7. 계획된 재시작

macOS·Docker 업데이트나 재부팅은 **항상 앱을 먼저 내린다.** Redis와 앱이 함께 꺼지면 접속 중이던 멤버의 끊김이 기록되지 않아 유령 방이 남는다.

1. 업데이트라면 먼저 오늘 백업이 있는지 본다: `cat ~/nomat/state/last-backup`
2. 앱을 내린다. 끊긴 멤버가 Redis에 기록된다.

   ```bash
   docker service scale nomat-back_spring-app=0
   ```

3. 재시작하거나 업데이트한다.
4. 데이터 스택이 모두 `1/1`인지 보고 앱을 되돌린다. 만료된 퇴장 예약이 처리되며 방이 정리된다.

   ```bash
   docker stack services nomat-data
   docker service scale nomat-back_spring-app=2
   curl -s https://api-dev.nomat.live/info
   ```

Docker Desktop 업데이트로 Swarm이 깨졌다면 [1.4](#14-운영-폴더와-swarm)의 `swarm init`과 네트워크 생성부터 다시 하고, `infra/data/deploy.sh`와 `infra/app/deploy.sh <SHA>`를 실행한다. 이름을 고정한 볼륨은 남아 있으므로 데이터는 그대로다.

---

## 8. 백업 복원

백업은 R2 버킷 `nomat-backup`의 `mysql/nomat-YYYY-MM-DD.sql.gz`다. Cloudflare 대시보드에서 내려받거나, 맥 미니에서 다음으로 받는다.

```bash
. ~/nomat/repo/infra/common.sh && load_env
export RCLONE_CONFIG_R2_TYPE=s3 RCLONE_CONFIG_R2_PROVIDER=Cloudflare RCLONE_CONFIG_R2_NO_CHECK_BUCKET=true \
  RCLONE_CONFIG_R2_ENDPOINT="$R2_ENDPOINT" RCLONE_CONFIG_R2_ACCESS_KEY_ID="$R2_ACCESS_KEY_ID" RCLONE_CONFIG_R2_SECRET_ACCESS_KEY="$R2_SECRET_ACCESS_KEY"
r2() { docker run --rm -e RCLONE_CONFIG_R2_TYPE -e RCLONE_CONFIG_R2_PROVIDER -e RCLONE_CONFIG_R2_NO_CHECK_BUCKET -e RCLONE_CONFIG_R2_ENDPOINT -e RCLONE_CONFIG_R2_ACCESS_KEY_ID -e RCLONE_CONFIG_R2_SECRET_ACCESS_KEY rclone/rclone:1.76.1 "$@"; }
r2 lsl r2:nomat-backup/mysql
r2 cat r2:nomat-backup/mysql/nomat-<날짜>.sql.gz > ~/nomat/restore.sql.gz
gunzip -c ~/nomat/restore.sql.gz | tail -1      # -- Dump completed
```

### 복원 연습 (서비스에 영향 없음)

빈 MySQL에 복원하고, 앱이 스키마 검증을 통과해 기동하는지 본다. MySQL·Redis·Elasticsearch·앱을 모두 **운영과 분리된 네트워크 `restore-net`에** 새로 띄운다. 연습용 앱을 운영 Redis에 붙이면 안 된다. 앱의 스케줄러가 매초 퇴장 예약과 라운드 마감을 가져가, 진행 중인 게임이 지워지고 유령 방이 남는다.

```bash
docker network create restore-net
docker run -d --name restore-db --network restore-net -e MYSQL_ROOT_PASSWORD=restore -e MYSQL_DATABASE=nomat mysql:8.0.39
docker run -d --name restore-redis --network restore-net redis:7.4.7
docker run -d --name restore-es --network restore-net -e discovery.type=single-node -e ELASTIC_PASSWORD=restore \
  -e xpack.security.http.ssl.enabled=false -e ES_JAVA_OPTS='-Xms512m -Xmx512m -XX:UseSVE=0' -e CLI_JAVA_OPTS=-XX:UseSVE=0 \
  junroot0909/elasticsearch-nori:9.0.4
until docker exec restore-db mysqladmin ping -h127.0.0.1 --silent 2>/dev/null; do sleep 2; done
until docker exec restore-es curl -s -o /dev/null http://localhost:9200; do sleep 2; done

gunzip -c ~/nomat/restore.sql.gz | docker exec -i restore-db sh -c 'MYSQL_PWD=restore exec mysql -uroot -h127.0.0.1 --default-character-set=utf8mb4 nomat'
docker exec restore-db sh -c 'MYSQL_PWD=restore exec mysql -uroot -h127.0.0.1 nomat -e "SHOW TABLES; SELECT COUNT(*) FROM playlist"'

# 실행 중인 앱과 같은 이미지를 연습용 값으로 띄운다. 운영 비밀값은 쓰지 않는다.
image="$(docker service inspect nomat-back_spring-app --format '{{.Spec.TaskTemplate.ContainerSpec.Image}}')"
docker run -d --name restore-app --network restore-net -e SPRING_PROFILES_ACTIVE=dev -e JAVA_TOOL_OPTIONS=-XX:MaxRAMPercentage=50 --memory 2g \
  -e SPRING_DATASOURCE_URL=jdbc:mysql://restore-db:3306/nomat -e SPRING_DATASOURCE_USERNAME=root -e SPRING_DATASOURCE_PASSWORD=restore \
  -e REDIS_HOST=restore-redis -e REDIS_PORT=6379 \
  -e ELASTICSEARCH_HOSTS=http://restore-es:9200 -e ELASTICSEARCH_USERNAME=elastic -e ELASTICSEARCH_PASSWORD=restore \
  -e JWT_KEY="$(openssl rand -hex 32)" \
  -e SPRING_SECURITY_OAUTH2_CLIENT_REGISTRATION_DISCORD_CLIENTID=x -e SPRING_SECURITY_OAUTH2_CLIENT_REGISTRATION_DISCORD_CLIENTSECRET=x "$image"
until docker exec restore-app curl -sf http://localhost:8081/health; do sleep 5; done       # {"status":"UP"...}가 나오면 성공
docker logs restore-app 2>&1 | grep -iE 'flyway|migrat' | tail -5                           # 새로 적용된 마이그레이션이 없어야 한다

docker rm -fv restore-app restore-es restore-redis restore-db; docker network rm restore-net
rm ~/nomat/restore.sql.gz
```

`/health`가 1분 넘게 응답하지 않으면 `docker logs restore-app`에서 원인을 본다.

### 실제 복원

⚠️ 현재 데이터를 백업 시점으로 되돌린다. 그 뒤의 쓰기는 사라진다.

```bash
launchctl bootout gui/$(id -u)/live.nomat.backup      # 복원 중인 DB가 백업되지 않게 한다
docker service scale nomat-back_spring-app=0
# 지금 상태를 먼저 덤프해 둔다
docker exec "$(db)" sh -c 'MYSQL_PWD="$MYSQL_ROOT_PASSWORD" exec mysqldump -uroot --single-transaction --quick --routines --triggers --events --no-tablespaces --set-gtid-purged=OFF nomat' | gzip > ~/nomat/before-restore.sql.gz
echo 'DROP DATABASE nomat; CREATE DATABASE nomat;' | sql
gunzip -c ~/nomat/restore.sql.gz | sql
echo 'TRUNCATE room; TRUNCATE room_entry; TRUNCATE room_playlist_track; TRUNCATE room_track_additional_title;' | sql
docker exec "$(docker ps -q --filter label=com.docker.swarm.service.name=nomat-data_redis)" redis-cli FLUSHALL
docker service scale nomat-back_spring-app=2
~/nomat/repo/infra/data/reindex-playlist.sh
~/nomat/repo/infra/backup/install.sh                  # 백업을 다시 켠다
```

Elasticsearch는 백업하지 않는다. 인덱스가 깨지면 앱을 한 번 띄워 인덱스를 만든 뒤 `reindex-playlist.sh`를 실행한다. 플레이리스트 쓰기가 없을 때 실행한다.

---

## 9. DB 접속

포트를 열지 않으므로 SSH로 들어가 컨테이너 안에서 실행한다.

```bash
docker exec -it "$(db)" sh -c 'MYSQL_PWD="$MYSQL_ROOT_PASSWORD" exec mysql -uroot nomat'
docker exec -it "$(docker ps -q --filter label=com.docker.swarm.service.name=nomat-data_redis)" redis-cli
```

GUI 도구가 필요하면 임시 포워더를 띄운다. Swarm 서비스가 아닌 단독 컨테이너라서 `127.0.0.1` 지정이 적용된다.

```bash
# 맥 미니
docker run -d --rm --name db-forward --network nomat-data -p 127.0.0.1:3306:3306 \
  alpine/socat:1.8.1.3 tcp-listen:3306,fork,reuseaddr tcp-connect:db:3306
# 맥북: 이 창을 열어 둔 채 GUI에서 127.0.0.1:13306 으로 접속한다
ssh -N -L 13306:127.0.0.1:3306 <사용자>@<맥 미니>
# 끝나면 맥 미니에서
docker stop db-forward
```

---

## 10. 유령 방 정리

정전처럼 계획되지 않은 재시작 뒤, 다시 접속하지 않은 멤버가 있는 방은 스스로 지워지지 않는다. 먼저 후보를 본다.

```sql
SELECT r.id, r.title, r.status, r.modified_date, COUNT(e.player_id) AS members
FROM room r LEFT JOIN room_entry e ON e.room_id = r.id
GROUP BY r.id ORDER BY r.modified_date;
```

⚠️ 방 하나만 지울 때는 그 방에 **아무도 접속해 있지 않은지** 확인한 뒤 `<ID>`를 바꿔 실행한다.

```sql
START TRANSACTION;
DELETE FROM room_track_additional_title WHERE room_id = <ID>;
DELETE FROM room_playlist_track WHERE room_id = <ID>;
DELETE FROM room_entry WHERE room_id = <ID>;
DELETE FROM room WHERE id = <ID>;
COMMIT;
```

모든 방을 지울 때는 앱을 내리고 방 테이블과 Redis를 함께 비운다. 접속 중인 사용자는 방에서 나가게 된다.

```bash
docker service scale nomat-back_spring-app=0
echo 'TRUNCATE room; TRUNCATE room_entry; TRUNCATE room_playlist_track; TRUNCATE room_track_additional_title;' | sql
docker exec "$(docker ps -q --filter label=com.docker.swarm.service.name=nomat-data_redis)" redis-cli FLUSHALL
docker service scale nomat-back_spring-app=2
```

---

## 11. 도난 대응

FileVault를 꺼 두었으므로 디스크를 가져가면 `~/nomat/.env`와 사용자 데이터를 읽을 수 있다. 다음을 **모두** 폐기한다. 위에서부터 급한 순서다.

| 폐기할 것 | 곳 |
|---|---|
| 맥 미니 기기 | Tailscale 관리 콘솔 → Machines에서 삭제 |
| 터널 토큰 | Cloudflare Zero Trust → 터널 삭제 후 재생성 |
| R2 API 토큰 | Cloudflare R2 → API 토큰 |
| Discord Client Secret | Discord 개발자 포털 → OAuth2 → Reset Secret |
| `JWT_KEY` | 새 값으로 교체 (모든 사용자가 다시 로그인한다) |
| Grafana Cloud API 토큰 | Grafana Cloud → Access Policies |
| MySQL·Elasticsearch 비밀번호 | 새 서버를 만들 때 새 값으로 |
| 맥 미니에 저장된 SSH 키와 로그인 세션 | GitHub 등 그 키가 등록된 곳. Apple 계정의 기기 목록에서 제거 |
| `MAC_MINI_*` 시크릿 | 새 서버의 값으로 교체 (서버의 호스트 개인키도 유출된 것으로 본다) |

이후 새 Mac에서 [초기 설정](#1-초기-설정) → [백업 복원](#8-백업-복원) 순서로 되살린다.

---

## 12. AWS 정리

전환 **14일 뒤**, 아래 조건을 모두 만족하고 **소유자가 명시적으로 승인했을 때만** 한다.

- [ ] R2 백업으로 복원 연습에 성공했다
- [ ] 재부팅 복구 시험에 성공했다
- [ ] 14일 동안 critical 장애가 없었다
- [ ] 소유자가 삭제를 승인했다

⚠️ 순서대로 지운다. 이 뒤로는 EC2로 되돌릴 수 없다.

1. 최종 EBS 스냅샷이나 MySQL 덤프가 보관되어 있는지 확인
2. CloudFront 배포가 남아 있으면 비활성화한 뒤 삭제 (2027-01-02부터 쓰지 않는다)
3. EC2 인스턴스와 EBS 볼륨
4. 탄력적 IP
5. 보안 그룹
6. 스냅샷 (1번에서 보관하기로 한 것은 제외)
7. ACM 인증서
8. Route53 **영역** — `dig +short NS nomat.live`가 Cloudflare를 가리키는지 확인한 뒤

이어서 정리한다: Cloudflare의 `api.dev` 레코드와 옛 인증서 검증 레코드, Discord의 옛 리다이렉트 URI, GitHub의 `EC2_HOST`·`EC2_USER`·`EC2_PRIVATE_KEY` 시크릿.

> **도메인 등록은 지우지 않는다.** Route53에 등록된 도메인이라면 영역(hosted zone)과 등록은 별개다.

---

## 13. 공개 주소가 응답하지 않을 때

`deploy.sh`가 공개 주소를 이유로 실패하거나, `nomat-back_cloudflared`가 롤백되었거나, `Tunnel connections` 알림이 왔을 때 본다.

```bash
docker stack services nomat-back
docker service logs --tail 50 nomat-back_cloudflared
curl -s -o /dev/null -w '%{http_code}\n' https://api-dev.nomat.live/info
```

| 증상 | 원인 | 조치 |
|---|---|---|
| 로그에 `Unauthorized: Tunnel not found`, `Failed to get tunnel` | 토큰이 지워진 터널의 것 | 대시보드에서 지금 터널의 토큰을 복사해 `.env`를 고치고 `infra/app/deploy.sh` 실행 |
| 로그는 정상인데 530(오류 1033) | `api-dev` 레코드가 다른 터널을 가리킴 | 레코드를 지우고, 터널의 공개 호스트를 다시 저장해 새로 만든다 |
| 502 | 터널은 맺었지만 nginx에 닿지 못함 | 공개 호스트의 대상이 `http://nginx:80`인지, 맥 미니에 따로 설치한 `cloudflared`가 없는지 본다: `pgrep -lf cloudflared` |
| 로그에 연결 시간 초과가 반복됨 | 집 인터넷이나 Cloudflare 장애 | 회복되면 스스로 다시 연결된다 |

토큰이 어느 터널의 것인지는 터널 ID로 확인한다. 토큰 자체는 출력하지 않는다.

```bash
(. ~/nomat/.env; printf '%s' "$CLOUDFLARE_TUNNEL_TOKEN" | base64 -d | sed -n 's/.*"t":"\([0-9a-f-]*\)".*/\1/p')
```

이 값이 대시보드의 터널 ID와 같아야 하고, `api-dev` CNAME의 대상이 `<터널 ID>.cfargotunnel.com`이어야 한다.
