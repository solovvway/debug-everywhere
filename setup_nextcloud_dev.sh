#!/bin/bash

# Выход при любой ошибке
set -e

# --- Проверка входных данных ---
if [ -z "$1" ]; then
    echo "Ошибка: Не указана версия Nextcloud."
    echo "Использование: $0 <тег_версии>"
    echo "Пример: $0 v31.0.9"
    exit 1
fi

VERSION=$1
# Убираем 'v' из начала тега для имени папки, если она есть
FOLDER_NAME_VERSION=${VERSION#v}
DIR_NAME="nextcloud-${FOLDER_NAME_VERSION}-dev"
GITHUB_REPO="https://github.com/nextcloud/server.git"

# --- Проверка существования папки ---
if [ -d "$DIR_NAME" ]; then
    echo "Ошибка: Директория '$DIR_NAME' уже существует. Удалите ее или выберите другую версию."
    exit 1
fi

echo "✅ Создаю окружение для Nextcloud версии '$VERSION' в папке '$DIR_NAME'..."

# --- Создание структуры папок ---
mkdir -p "$DIR_NAME/.vscode"
cd "$DIR_NAME"

# --- Клонирование исходного кода ---
echo "⏳ Клонирую исходный код из репозитория (тег: $VERSION)..."
git clone --depth 1 --branch "$VERSION" "$GITHUB_REPO" ./src
echo "✅ Исходный код успешно скачан в папку 'src'."

# --- Создание Dockerfile для отладки ---
echo "⏳ Создаю Dockerfile с Xdebug..."
cat <<EOF > Dockerfile
# Используем официальный образ Nextcloud с Apache
FROM nextcloud:apache

# Устанавливаем зависимости для сборки Xdebug и сам Xdebug
RUN apt-get update && apt-get install -y \$PHPIZE_DEPS \\
    && pecl install xdebug \\
    && docker-php-ext-enable xdebug

# Создаем конфигурацию для Xdebug 3
# Документация: https://xdebug.org/docs/all_settings
RUN echo "[xdebug]" > /usr/local/etc/php/conf.d/docker-php-xdebug.ini && \\
    echo "zend_extension=xdebug" >> /usr/local/etc/php/conf.d/docker-php-xdebug.ini && \\
    echo "xdebug.mode=debug" >> /usr/local/etc/php/conf.d/docker-php-xdebug.ini && \\
    # 'yes' заставляет Xdebug пытаться подключиться при каждом запросе. Удобно для разработки.
    echo "xdebug.start_with_request=yes" >> /usr/local/etc/php/conf.d/docker-php-xdebug.ini && \\
    # Порт, который будет слушать VS Code
    echo "xdebug.client_port=9003" >> /usr/local/etc/php/conf.d/docker-php-xdebug.ini && \\
    # Специальное имя хоста для подключения из контейнера Docker к хост-машине
    echo "xdebug.client_host=172.17.0.1" >> /usr/local/etc/php/conf.d/docker-php-xdebug.ini && \\
    # Лог для отладки самого Xdebug
    echo "xdebug.log=/tmp/xdebug.log" >> /usr/local/etc/php/conf.d/docker-php-xdebug.ini

# Отключаем OPcache для разработки, чтобы видеть изменения в PHP файлах сразу
RUN echo "opcache.enable=0" >> /usr/local/etc/php/conf.d/docker-php-opcache-disable.ini
EOF
echo "✅ Dockerfile создан."

# --- Создание docker-compose.yml ---
echo "⏳ Создаю docker-compose.yml..."
cat <<EOF > docker-compose.yml
version: '3.8'

services:
  # Сервис базы данных PostgreSQL
  db:
    image: postgres:15-alpine
    restart: always
    volumes:
      - db_data:/var/lib/postgresql/data
    env_file:
      - .env
    environment:
      - POSTGRES_DB=\${POSTGRES_DB}
      - POSTGRES_USER=\${POSTGRES_USER}
      - POSTGRES_PASSWORD=\${POSTGRES_PASSWORD}

  # Сервис Redis для кэширования и блокировок
  redis:
    image: redis:alpine
    restart: always

  # Основной сервис приложения Nextcloud
  app:
    # Собираем образ из нашего Dockerfile
    build: .
    restart: always
    ports:
      # Пробрасываем порт 8080 хоста на порт 80 контейнера
      - "8080:80"
    volumes:
      # САМОЕ ВАЖНОЕ: монтируем наш скачанный исходный код в контейнер
      - ./src:/var/www/html
    environment:
      # Подключение к PostgreSQL
      - POSTGRES_HOST=db
      - POSTGRES_DB=\${POSTGRES_DB}
      - POSTGRES_USER=\${POSTGRES_USER}
      - POSTGRES_PASSWORD=\${POSTGRES_PASSWORD}
      # Подключение к Redis
      - REDIS_HOST=redis
      # Указываем имя и пароль администратора Nextcloud
      - NEXTCLOUD_ADMIN_USER=admin
      - NEXTCLOUD_ADMIN_PASSWORD=\${NEXTCLOUD_ADMIN_PASSWORD}
      # Доверенный домен
      - NEXTCLOUD_TRUSTED_DOMAINS=localhost:8080
      # Отключаем проверку HTTPS для локальной разработки
      - APACHE_DISABLE_REWRITE_IP=1
    depends_on:
      - db
      - redis

volumes:
  db_data:
EOF
echo "✅ docker-compose.yml создан."

# --- Создание .env файла для секретов ---
echo "⏳ Создаю .env файл с учетными данными..."
DB_PASSWORD=$(openssl rand -base64 12)
ADMIN_PASSWORD=$(openssl rand -base64 12)
cat <<EOF > .env
# Учетные данные для базы данных PostgreSQL
POSTGRES_DB=nextcloud
POSTGRES_USER=nextcloud
POSTGRES_PASSWORD=${DB_PASSWORD}

# Учетные данные для администратора Nextcloud
NEXTCLOUD_ADMIN_PASSWORD=${ADMIN_PASSWORD}
EOF
echo "✅ .env файл создан. Пароль администратора: ${ADMIN_PASSWORD}"

# --- Создание конфигурации для VS Code ---
echo "⏳ Создаю конфигурацию для отладки в VS Code (.vscode/launch.json)..."
cat <<EOF > .vscode/launch.json
{
    "version": "0.2.0",
    "configurations": [
        {
            "name": "Listen for Xdebug",
            "type": "php",
            "request": "launch",
            "port": 9003,
            "pathMappings": {
                // Путь внутри контейнера
                "/var/www/html": "\${workspaceFolder}/src" // Путь на вашей машине (в проекте VS Code)
            },
            "xdebugSettings": {
                "max_data": 1024,
                "max_children": 100
            }
        }
    ]
}
EOF
echo "✅ Конфигурация VS Code создана."

# --- Создание .gitignore ---
echo "⏳ Создаю .gitignore..."
cat <<EOF > .gitignore
# Локальные файлы и секреты
.env
db_data/
.vscode/

# Игнорируем исходный код, т.к. управляем им через git clone, а не как часть проекта
/src/
EOF
echo "✅ .gitignore создан."

sudo chown -R www-data:www-data $DIR_NAME/src/config $DIR_NAME/src/custom_apps $DIR_NAME/src/data $DIR_NAME/src/themes

# --- Финальные инструкции ---
echo ""
echo "🎉 Готово! Ваше окружение для разработки Nextcloud $VERSION создано."
echo ""
echo "--- Следующие шаги: ---"
echo "1. Перейдите в созданную директорию:"
echo "   cd $DIR_NAME"
echo ""
echo "2. Откройте папку в Visual Studio Code:"
echo "   code ."
echo "   (убедитесь, что у вас установлено расширение 'PHP Debug' от Xdebug)"
echo ""
echo "3. В VS Code нажмите F5 (или 'Run' -> 'Start Debugging'), чтобы запустить отладчик в режиме прослушивания."
echo ""
echo "4. В терминале, находясь в папке '$DIR_NAME', запустите контейнеры:"
echo "   docker-compose up --build -d"
echo "   (Первый запуск может занять несколько минут, т.к. будет собираться образ и устанавливаться Nextcloud)"
echo ""
echo "5. Откройте в браузере http://localhost:8080"
echo "   Логин: admin"
echo "   Пароль: ${ADMIN_PASSWORD}"
echo ""
echo "6. Поставьте breakpoint в любом PHP-файле в папке 'src' и обновите страницу в браузере. VS Code должен остановиться на breakpoint."
echo ""
echo "Для остановки окружения используйте: docker-compose down"

