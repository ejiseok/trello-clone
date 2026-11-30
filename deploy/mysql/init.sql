-- EC2 배포 서버용 DB/계정 생성 SQL (MySQL 8.4 Community, Amazon Linux 2023)
-- 실행: mysql -u root -p < /tmp/init.sql   (실행 전에 <비밀번호>를 바꾼다. 로컬과 다른 값으로!)
--
-- 비밀번호 규칙 (MySQL 기본 validate_password 정책):
--   8자 이상 + 대문자 + 소문자 + 숫자 + 특수문자를 각각 1개 이상 포함해야 한다.
--   특수문자는 ! _ - 중에서 고른다. @ : / # ? % 는 DATABASE_URL을 깨뜨리므로 쓰지 않는다.
-- 배포 서버에는 테스트 DB(trello_test)를 만들지 않는다.

CREATE DATABASE IF NOT EXISTS trello
  CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;

CREATE USER IF NOT EXISTS 'trello'@'localhost' IDENTIFIED BY '<비밀번호>';
CREATE USER IF NOT EXISTS 'trello'@'127.0.0.1' IDENTIFIED BY '<비밀번호>';

GRANT ALL PRIVILEGES ON trello.* TO 'trello'@'localhost', 'trello'@'127.0.0.1';
FLUSH PRIVILEGES;
