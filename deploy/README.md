# EC2 배포 가이드 (Amazon Linux 2023 + Nginx + MySQL)

VPC와 EC2를 만든 직후부터, GitHub 저장소를 클론해서 브라우저로 접속되기까지의 순서다.

**전제**
- EC2 OS: **Amazon Linux 2023**, 기본 사용자 `ec2-user`, 패키지 관리자 `dnf`
- 저장소 클론 위치: `/home/ec2-user/trello-clone`
- DB: **MySQL 8.4 Community** (Amazon Linux 기본 저장소에는 MariaDB만 있으므로 MySQL 공식 저장소를 추가한다)
- 프리 티어(t2.micro / t3.micro, 메모리 1GB)도 가능하다. 단, 프론트 빌드 때문에 2단계의 스왑 설정이 필요하다.

```
브라우저 ──80──▶ Nginx ─┬─ /        → /var/www/trello (frontend dist/)
                        └─ /api/... → 127.0.0.1:8000 (uvicorn, systemd)
                                         └─▶ MySQL 127.0.0.1:3306
```

---

## 0. AWS 콘솔에서 확인할 것

| 항목 | 확인 내용 |
|---|---|
| VPC | CIDR `10.10.0.0/16` |
| 서브넷 | 퍼블릭 서브넷(예: `10.10.1.0/24`)에 EC2가 있음 |
| 라우팅 테이블 | 퍼블릭 서브넷에 연결됨, `0.0.0.0/0 → 인터넷 게이트웨이` |
| 인터넷 게이트웨이 | VPC에 연결(Attached)됨 |
| 탄력적 IP | EC2에 연결됨 (재시작해도 IP가 바뀌지 않게) |
| 보안 그룹 인바운드 | 22: **내 IP** / 80: `0.0.0.0/0` / (HTTPS를 쓰면 443) / **3306은 열지 않음** |

---

## 1. SSH 접속 (내 PC에서)

```bash
chmod 400 ~/Downloads/<키페어>.pem
ssh -i ~/Downloads/<키페어>.pem ec2-user@<탄력적IP>
```

접속이 안 되면 보안 그룹 22번 규칙의 "내 IP"가 현재 IP와 같은지, 라우팅 테이블과 IGW 설정이 맞는지 확인한다.

---

## 2. 기본 패키지 + 스왑 (여기부터 EC2에서 실행)

```bash
sudo dnf update -y
sudo dnf install -y git nginx rsync
```

메모리가 1GB인 인스턴스는 `npm run build` 중에 메모리가 부족해서 멈출 수 있다. 2GB 스왑을 추가한다.

```bash
sudo dd if=/dev/zero of=/swapfile bs=1M count=2048
sudo chmod 600 /swapfile
sudo mkswap /swapfile
sudo swapon /swapfile
echo '/swapfile none swap sw 0 0' | sudo tee -a /etc/fstab
free -h      # Swap: 2.0Gi 가 보이면 성공
```

---

## 3. Node.js 22 + uv 설치

Vite 8은 Node 20.19 이상이 필요하다. NodeSource 저장소로 Node 22를 설치한다.

```bash
curl -fsSL https://rpm.nodesource.com/setup_22.x | sudo bash -
sudo dnf install -y nodejs
node -v      # v22.x

curl -LsSf https://astral.sh/uv/install.sh | sh
source $HOME/.local/bin/env
uv --version
```

> Amazon Linux 2023의 기본 Python은 3.9다. 백엔드는 3.12가 필요한데, `uv sync`를 실행하면 uv가 `backend/.python-version`을 보고 Python 3.12를 자동으로 내려받는다. 따로 설치할 필요가 없다.

---

## 4. 저장소 클론

**공개 저장소라면**

```bash
cd ~
git clone https://github.com/ejiseok/trello-clone.git
```

**비공개 저장소라면**: EC2용 배포 키(읽기 전용)를 만들어 등록한다.

```bash
ssh-keygen -t ed25519 -C "ec2-deploy" -f ~/.ssh/id_ed25519 -N ""
cat ~/.ssh/id_ed25519.pub
```

출력된 공개키를 GitHub 저장소 → Settings → Deploy keys → Add deploy key에 붙여 넣는다. "Allow write access"는 체크하지 않는다. 그다음 클론한다.

```bash
cd ~
git clone git@github.com:ejiseok/trello-clone.git
```

---

## 5. MySQL 8.4 설치 및 세팅

### 5-1. 설치

```bash
sudo dnf install -y https://dev.mysql.com/get/mysql84-community-release-el9-4.noarch.rpm
sudo dnf install -y mysql-community-server
```

> 첫 줄이 404 오류로 실패하면 https://dev.mysql.com/downloads/repo/yum/ 에서 "Red Hat Enterprise Linux 9" 항목의 MySQL 8.4 파일명을 확인해서 바꾼다.

### 5-2. 외부 접속 차단 (시작하기 전에)

MySQL 공식 패키지는 기본적으로 **모든 네트워크 인터페이스**에서 접속을 받는다. 서버 안에서만 쓰도록 막는다.

```bash
sudo tee -a /etc/my.cnf > /dev/null <<'EOF'

# trello: 같은 인스턴스(127.0.0.1)에서만 접속 허용
bind-address=127.0.0.1
mysqlx=OFF
EOF
```

> `/etc/my.cnf`의 마지막 섹션이 `[mysqld]`이므로 맨 끝에 덧붙이면 된다. `sudo tail -n 20 /etc/my.cnf`로 `[mysqld]` 아래에 들어갔는지 확인한다.

### 5-3. 시작 + root 비밀번호 변경

```bash
sudo systemctl enable --now mysqld
sudo grep 'temporary password' /var/log/mysqld.log    # 맨 끝의 임시 root 비밀번호를 복사
mysql -u root -p                                       # 임시 비밀번호 입력
```

```sql
ALTER USER 'root'@'localhost' IDENTIFIED BY '<새 root 비밀번호>';
exit
```

외부 접속이 막혔는지 확인한다.

```bash
sudo ss -tlnp | grep mysqld     # 127.0.0.1:3306 만 보이면 OK
```

> **비밀번호 규칙**: MySQL 기본 정책상 8자 이상이어야 하고, 대문자·소문자·숫자·특수문자를 각각 1개 이상 넣어야 한다. 특수문자는 `!` `_` `-` 중에서 고른다. `@ : / # ? %`는 `DATABASE_URL`을 깨뜨리므로 쓰지 않는다. (예: `Trello_Deploy2026!`)

### 5-4. 앱용 DB와 계정 만들기

**로컬과 다른 비밀번호**를 쓴다.

```bash
cd ~/trello-clone
cp deploy/mysql/init.sql /tmp/init.sql
nano /tmp/init.sql            # <비밀번호> 두 군데를 실제 비밀번호로 바꾼다
mysql -u root -p < /tmp/init.sql
rm /tmp/init.sql              # 비밀번호가 담긴 파일은 지운다

mysql -u trello -p -h 127.0.0.1 -e "SHOW DATABASES;"   # trello 가 보이면 성공
```

> `nano`가 없으면 `sudo dnf install -y nano`로 설치하거나 `vi`를 쓴다.

---

## 6. 백엔드 세팅

```bash
cd ~/trello-clone/backend
uv sync --frozen --no-dev          # Python 3.12 다운로드 + .venv 생성

# JWT 비밀키 생성 → 출력값을 복사해 둔다
python3 -c "import secrets; print(secrets.token_urlsafe(48))"

cp .env.example .env
nano .env
chmod 600 .env
```

`backend/.env` 배포용 값:

```dotenv
DATABASE_URL=mysql+pymysql://trello:<배포용비밀번호>@127.0.0.1:3306/trello?charset=utf8mb4
JWT_SECRET_KEY=<위에서 생성한 값>
JWT_EXPIRE_MINUTES=1440
CORS_ORIGINS=
```

- `TEST_DATABASE_URL` 줄은 지운다. 배포 서버에서는 테스트를 돌리지 않는다.
- `CORS_ORIGINS`는 비워 둔다. Nginx가 프론트와 API를 같은 origin으로 서빙하기 때문이다.

테이블을 만들고 실행해 본다.

```bash
uv run --no-dev alembic upgrade head
uv run --no-dev uvicorn app.main:app --host 127.0.0.1 --port 8000
```

다른 SSH 창에서 `curl http://127.0.0.1:8000/api/health`를 실행해서 정상 응답이 오면 `Ctrl+C`로 종료한다.

---

## 7. 백엔드를 systemd 서비스로 등록

SSH를 끊거나 서버를 재부팅해도 백엔드가 자동으로 실행되게 한다.

```bash
sudo cp ~/trello-clone/deploy/systemd/trello-backend.service /etc/systemd/system/
sudo systemctl daemon-reload
sudo systemctl enable --now trello-backend
sudo systemctl status trello-backend      # active (running) 확인, q로 나가기
curl http://127.0.0.1:8000/api/health
```

로그 보기: `journalctl -u trello-backend -n 50 --no-pager` (실시간으로 보려면 `-f`)

---

## 8. 프론트엔드 빌드

```bash
cd ~/trello-clone/frontend
npm ci
npm run build                     # frontend/dist 생성

sudo mkdir -p /var/www/trello
sudo rsync -a --delete dist/ /var/www/trello/
```

> 빌드가 멈추거나 `Killed`가 뜨면 2단계 스왑이 켜져 있는지 확인한다. 그래도 안 되면 내 PC에서 빌드한 뒤 `dist/`만 업로드한다:
> `scp -i <키>.pem -r frontend/dist ec2-user@<탄력적IP>:~/dist` → EC2에서 `sudo rsync -a --delete ~/dist/ /var/www/trello/`

---

## 9. Nginx 설정

Amazon Linux의 Nginx는 `sites-available` 대신 `/etc/nginx/conf.d/*.conf`를 읽는다.

```bash
sudo cp ~/trello-clone/deploy/nginx/trello.conf /etc/nginx/conf.d/trello.conf
sudo nginx -t                    # "syntax is ok", "test is successful"
sudo systemctl enable --now nginx
sudo systemctl reload nginx
curl http://localhost/api/health
```

> `nginx -t` 결과에 `conflicting server name "_"` **경고**가 보일 수 있다. `/etc/nginx/nginx.conf`에 들어 있는 기본 server 블록과 이름이 겹쳐서 나오는 경고다. `trello.conf`가 `default_server`라서 우선 적용되므로 무시해도 된다.

---

## 10. 브라우저에서 확인

`http://<탄력적IP>`에 접속해서 다음을 확인한다.

1. 회원가입 → 로그인
2. 보드 생성 → 리스트/카드 추가 → 드래그 앤 드롭
3. `/boards/...` 주소에서 **새로고침**해도 화면이 정상으로 나오는지 (SPA fallback 확인)
4. 다른 계정을 만들어 멤버로 초대하고, 초대받은 계정에서 보드가 보이는지
5. `sudo reboot` 후 1~2분 기다렸다가 다시 접속해도 동작하는지 (mysqld, trello-backend, nginx 자동 시작 확인)

---

## 11. 코드 수정 후 재배포

로컬에서 커밋하고 push한 다음, EC2에서 다음을 실행한다.

```bash
cd ~/trello-clone && bash deploy/update.sh
```

git pull → 의존성 설치 → 마이그레이션 → 프론트 빌드·복사 → 백엔드 재시작 → 헬스체크를 한 번에 실행한다.

---

## 문제 해결

| 증상 | 원인 / 확인 |
|---|---|
| 브라우저에서 접속 자체가 안 됨 (타임아웃) | 보안 그룹 80 인바운드, 라우팅 테이블 IGW, 탄력적 IP 연결 확인 |
| Nginx 기본 환영 페이지가 뜸 | `conf.d/trello.conf`가 없거나 `nginx -t` 실패 → 9단계 다시 |
| `502 Bad Gateway` | 백엔드가 꺼져 있음 → `systemctl status trello-backend`, `journalctl -u trello-backend -n 50` |
| 백엔드 로그에 `Access denied for user 'trello'` | `.env`의 비밀번호가 5-4단계와 다름 |
| `.env` 비밀번호는 맞는데도 접속 실패 | 비밀번호에 `@ : / # ? %`가 들어 있음 → 비밀번호를 바꾼다 (`ALTER USER`) |
| `Your password does not satisfy the current policy` | 5-3의 비밀번호 규칙을 지키지 않음 |
| 백엔드 로그에 `Table ... doesn't exist` | `uv run alembic upgrade head`를 실행하지 않음 |
| `/boards/1`에서 새로고침하면 404 | Nginx `try_files ... /index.html` 누락 → `trello.conf` 확인 |
| 화면은 나오는데 API 호출이 실패함 | 개발자도구 Network 탭에서 요청이 `/api/...`(상대 경로)로 가는지 확인 |
| `npm run build` 중 `Killed` | 메모리 부족 → 스왑 확인, 또는 로컬에서 빌드해서 업로드 |
| `ss`에 `0.0.0.0:3306` 또는 `*:3306`이 보임 | 5-2의 `bind-address`가 `[mysqld]` 섹션에 없음 → 수정 후 `sudo systemctl restart mysqld` |
