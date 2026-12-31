# Spec Delta

## ADDED Requirements

### Requirement: 공개 경로 단절을 통지한다
시스템은 앱이 정상이어도 공개 터널이 끊겨 사용자가 접속할 수 없는 상태를 critical로 통지해야(MUST) 한다. 알림은 대시보드의 터널 연결 패널을 미러링해야(MUST) 한다.

#### Scenario: 터널 연결이 모두 끊김
- **WHEN** 터널의 활성 연결 수가 0이거나 지표가 사라진 상태가 5분 이상 지속
- **THEN** `#nomat-critical`에 통지가 전송되어야 한다

#### Scenario: 맥 미니 전원이 꺼짐
- **WHEN** 맥 미니가 꺼져 모든 지표 송신이 멈춤
- **THEN** 10분 안에 `#nomat-critical`에 통지가 전송되어야 한다

### Requirement: 백업 지연을 통지한다
시스템은 마지막 백업 성공 시각이 오래되었거나 확인되지 않으면 통지해야(MUST) 한다. 알림은 대시보드의 마지막 백업 경과 시간 패널을 미러링해야(MUST) 한다.

#### Scenario: 백업이 하루 넘게 성공하지 못함
- **WHEN** 마지막 백업 성공 후 26시간이 지남
- **THEN** `#nomat-warning`에 통지가 전송되어야 한다

## MODIFIED Requirements

### Requirement: 자원 압박 알림은 해당 패널을 미러링

시스템은 자원 패널을 미러링해 고갈 추세를 통지해야(MUST) 한다. Heap은 패널과 동일하게 클러스터 단위로 평가하고, GC·CPU·Tomcat·최대 응답시간·노드 자원은 각 패널 쿼리를 그대로 쓴다. 외부 시스템: Mimir(메트릭, node-exporter 포함).

#### Scenario: Heap 압박 (패널과 동일한 클러스터 단위)
- **WHEN** `sum(jvm_memory_used_bytes{job="spring-app",area="heap"}) / sum(jvm_memory_max_bytes{job="spring-app",area="heap"})`가 0.9를 초과한 상태가 10분 이상 지속
- **THEN** `#nomat-warning`에 통지가 전송되어야 한다
- **AND** 평가는 "Heap used %" 패널과 동일하게 instance 합산(클러스터 단위)이어야 한다

#### Scenario: GC·CPU·Tomcat·최대 응답시간 포화
- **WHEN** GC pause 비율(`rate(jvm_gc_pause_seconds_sum[5m]) > 0.15`), Process CPU(`process_cpu_usage > 0.85`), Tomcat 스레드(`tomcat_threads_busy_threads / tomcat_threads_config_max_threads > 0.85`), 또는 Max latency(`max by(uri)(http_server_requests_seconds_max) > 2`) 중 하나가 지정 `for` 기간 지속
- **THEN** `#nomat-warning`에 통지가 전송되어야 한다

#### Scenario: 노드 디스크·파일시스템·메모리·CPU
- **WHEN** 서버 디스크(`node_filesystem_avail_bytes{node="mac-mini"} / node_filesystem_size_bytes < 0.10`)·파일시스템 읽기전용(`node_filesystem_readonly == 1`)은 critical, 노드 메모리(`MemAvailable/MemTotal < 0.10`)·CPU Busy(`> 0.9`)·서버 디스크(`< 0.15`)는 warning 조건이 지정 `for` 기간 지속
- **THEN** 해당 심각도 채널에 통지가 전송되어야 한다
