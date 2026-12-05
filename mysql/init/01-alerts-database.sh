#!/bin/sh
# Database-per-service on a shared MySQL server: the alerts service gets its own
# schema and a user that can only touch that schema. Runs once, on first start of an empty volume.
set -eu

mysql --protocol=socket -uroot -p"${MYSQL_ROOT_PASSWORD}" <<SQL
CREATE DATABASE IF NOT EXISTS \`${ALERTS_DB_DATABASE}\` CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;
CREATE USER IF NOT EXISTS '${ALERTS_DB_USERNAME}'@'%' IDENTIFIED BY '${ALERTS_DB_PASSWORD}';
GRANT ALL PRIVILEGES ON \`${ALERTS_DB_DATABASE}\`.* TO '${ALERTS_DB_USERNAME}'@'%';
FLUSH PRIVILEGES;
SQL
