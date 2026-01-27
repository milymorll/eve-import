#!/bin/bash

# --- КОНФИГУРАЦИЯ ---
BASE_DIR="/opt/unetlab/addons/qemu"
WRAPPER="/opt/unetlab/wrappers/unl_wrapper"
ICON_DEST="/opt/unetlab/html/images/icons/" # Путь для иконок
# Пути для поиска шаблонов EVE-NG
TEMPLATE_DIRS=(
    "/opt/unetlab/html/templates/"
    "/opt/unetlab/html/templates/intel/"
    "/opt/unetlab/html/templates/amd/"
)

# Проверка прав root
if [ "$EUID" -ne 0 ]; then 
  echo "Ошибка: Запустите скрипт с правами root (sudo)."
  exit 1
fi

# --- БАЗА ДАННЫХ ПРЕФИКСОВ (Short Name -> EVE Prefix) ---
declare -A MAP
declare -A DESC_MAP # Дополнительный массив для описаний (Help)

# --- CISCO ---
MAP["csr"]="csr1000vng-"       # Предпочитаем NG (16.x/17.x)
MAP["csr1000v"]="csr1000v-"    # Legacy 3.x
MAP["cat9k"]="cat9kv-"
MAP["nexus"]="nxosv9k-"
MAP["ftd"]="firepower6-"       # Firepower 6 FTD
MAP["fmc"]="firepower6-"       # Firepower 6 FMC
MAP["wlc"]="vwlc-"
MAP["waas"]="vwaas-"
MAP["sdwan-edge"]="catvedge-"
MAP["sdwan-manage"]="catmanager-"
MAP["sdwan-smart"]="vtsmart-"
MAP["sdwan-bond"]="vtbond-"

# --- LINUX / GENERAL ---
MAP["mt"]="mikrotik-"

# --- SECURITY / FW ---
MAP["palo"]="paloalto-"
MAP["forti"]="fortinet-"
MAP["fortigate"]="fortinet-"
MAP["check"]="cpsg-"           # Checkpoint Gateway
MAP["f5"]="bigip-"

# --- JUNIPER ---
MAP["juniper"]="vsrxng-"       # Default to vSRX NG

# --- OTHER VENDORS ---
MAP["arista"]="veos-"
MAP["huaweiar"]="huaweiar1k-"
MAP["huaweiusg"]="huaweiusg6kv-"
MAP["huaweice"]="huaweice12800-"
MAP["extreme"]="extremexos-"
MAP["nokia"]="timos-"
MAP["citrix"]="nsvpx-"
MAP["netscaler"]="nsvpx-"
MAP["vmware"]="esxi-"
MAP["velocloud"]="veloedge-"
MAP["versa"]="versavnf-"

# --- DYNAMIC MAP GENERATION FROM YML ---
# Сканируем папки конфигов, чтобы дополнить MAP и получить описания
for dir in "${TEMPLATE_DIRS[@]}"; do
    if [ -d "$dir" ]; then
        # Ищем все .yml файлы
        for yml in "$dir"*.yml; do
            # Проверяем, существует ли файл (защита от пустых папок)
            [ -e "$yml" ] || continue
            
            # Получаем имя файла без расширения (это ключ шаблона в EVE)
            fname=$(basename "$yml" .yml)
            
            # Парсим параметр 'name: ...' из файла для описания
            # sed удаляет 'name: ' и лишние пробелы, tr удаляет возврат каретки
            desc=$(grep -m 1 "^name:" "$yml" | sed 's/^name:[[:space:]]*//' | tr -d '\r')
            
            # Сохраняем описание в отдельный массив (ключ - имя файла шаблона)
            if [ -n "$desc" ]; then
                DESC_MAP["$fname"]="$desc"
            fi
            
            # Если ключа еще нет в основном MAP (не переопределен вручную выше), добавляем его
            # Стандартная логика EVE: имя файла шаблона 'abc' -> префикс папки 'abc-'
            if [ -z "${MAP[$fname]}" ]; then
                MAP["$fname"]="${fname}-"
            fi
        done
    fi
done

# --- ФУНКЦИЯ ОПРЕДЕЛЕНИЯ ДИСКА ---
get_target_disk() {
    local prefix=$1
    case $prefix in
        # --- SATA (sataa.qcow2) ---
        "nxosv9k-"|"extremexos-"|"sonicwall-"|"kerio-")
            echo "sataa.qcow2"
            ;;
            
        # --- MEGASASA (megasasa.qcow2) ---
        "vwlc-")
            echo "megasasa.qcow2"
            ;;

        # --- SCSI (scsia.qcow2) ---
        "firepower-"|"sourcefire-")
            echo "scsia.qcow2"
            ;;

        # --- IDE (hda.qcow2) ---
        "mikrotik-"|"win-"|"winserver-"|"asa-"|"a10-"|"acs-"|"ampcloud-"|"barracuda-"|\
        "cda-"|"cips-"|"clearpass-"|"cpsg-"|"esxi-"|"fpfw-"|"fpsmc-"|"hpvsr-"|"ise-"|\
        "nsx-"|"olive-"|"ostinato-"|"osx-"|"silveredge-"|"silverorch-"|"sterra-"|\
        "stealth-"|"timos-"|"veos-"|"vnam-"|"vqfxpfe-"|"vqfxre-"|"xrv-")
            echo "hda.qcow2"
            ;;

        # --- VIRTIO (virtioa.qcow2) ---
        *)
            echo "virtioa.qcow2"
            ;;
    esac
}

# --- ФУНКЦИЯ СПРАВКИ ---
show_help() {
    echo "Использование: $0 -type <тип> [-name <имя>] [-disk <файл_образа>] [-icon <файл_иконки>] ..."
    echo ""
    echo "Папка назначения: $BASE_DIR"
    echo ""
    echo "Параметры:"
    echo "  -type    : Тип образа (cisco, linux, mikrotik и т.д.)"
    echo "  -disk    : Путь к файлу образа (qcow2, img, vmdk). Обязательно, если не используется -create."
    echo "  -name    : (Опционально) Имя после префикса. Обязательно, если используется -create."
    echo "  -config  : (Опционально) Путь к yml файлу конфигурации. Внимание: копируется в системные шаблоны!"
    echo "  -iso     : (Опционально) Путь к ISO файлу (будет скопирован как cdrom.iso)."
    echo "  -icon    : (Опционально) Путь к файлу иконки (png). Будет скопирован в $ICON_DEST."
    echo "  -create  : (Опционально) Создать пустой qcow2 диск указанного размера (например, 20G). Файл образа при этом не требуется."
    echo ""
    echo "Примеры:"
    echo "  $0 -type linux -disk ubuntu.qcow2"
    echo "  $0 -type nexus -name core-sw -disk n9k.qcow2 -icon my_switch.png"
    echo "  $0 -type mikrotik -name router-1 -disk chr.img -config init.yml"
    echo "  $0 -type winserver -name just-disk -create 50G -iso install.iso"
    echo ""
    echo "Доступные типы (и их префиксы):"
    echo "---------------------------------"
    # Сортировка и вывод с описанием из YML
    for K in "${!MAP[@]}"; do 
        prefix="${MAP[$K]}"
        # Пытаемся найти описание по ключу (K)
        desc="${DESC_MAP[$K]}"
        
        # Если описания по ключу нет (это алиас, например 'juniper'), 
        # пытаемся найти описание по "чистому" префиксу назначения (удаляя тире на конце)
        if [ -z "$desc" ]; then
            real_template_name=${prefix%-}
            desc="${DESC_MAP[$real_template_name]}"
        fi

        if [ -n "$desc" ]; then
            printf "%-15s -> %s  (%s)\n" "$K" "$prefix" "$desc"
        else
            printf "%-15s -> %s\n" "$K" "$prefix"
        fi
    done | sort
    echo "---------------------------------"
}

# --- ПАРСИНГ АРГУМЕНТОВ ---
TYPE=""
FILE=""
CUSTOM_NAME=""
CONFIG_FILE=""
CD_ROM_FILE=""
CREATE_SIZE=""
ICON_FILE=""

while [[ $# -gt 0 ]]; do
    key="$1"
    case $key in
        -type)
        TYPE="$2"
        shift; shift
        ;;
        -name)
        CUSTOM_NAME="$2"
        shift; shift
        ;;
        -config)
        CONFIG_FILE="$2"
        shift; shift
        ;;
        -iso)
        CD_ROM_FILE="$2"
        shift; shift
        ;;
        -create)
        CREATE_SIZE="$2"
        shift; shift
        ;;
        -icon)
        ICON_FILE="$2"
        shift; shift
        ;;
        -disk)
        FILE="$2"
        shift; shift
        ;;
        -h|--help)
        show_help
        exit 0
        ;;
        *)
        # Обратная совместимость: если параметр не распознан, считаем его файлом,
        # но только если FILE еще не был задан через -disk
        if [ -z "$FILE" ]; then
            FILE="$1"
        fi
        shift
        ;;
    esac
done

# --- ОБНОВЛЕННАЯ ЛОГИКА: ОБРАБОТКА КОНФИГА И МАППИНГ ---
if [ -n "$CONFIG_FILE" ]; then
    if [ ! -f "$CONFIG_FILE" ]; then
        echo "Ошибка: Файл конфигурации '$CONFIG_FILE' не найден."
        exit 1
    fi

    echo ">>> Обнаружен конфиг. Интеграция в системные шаблоны EVE-NG..."
    
    # Получаем имя шаблона из имени файла (например, myrouter.yml -> myrouter)
    config_fname=$(basename "$CONFIG_FILE" .yml)
    
    # 1. Копируем во ВСЕ папки шаблонов
    for t_dir in "${TEMPLATE_DIRS[@]}"; do
        if [ -d "$t_dir" ]; then
            echo "    Копирование в: $t_dir${config_fname}.yml"
            cp -f "$CONFIG_FILE" "$t_dir${config_fname}.yml"
        fi
    done

    # 2. Обновляем маппинг "на лету", чтобы скрипт увидел новый тип
    # Парсим описание
    desc=$(grep -m 1 "^name:" "$CONFIG_FILE" | sed 's/^name:[[:space:]]*//' | tr -d '\r')
    
    if [ -n "$desc" ]; then
        DESC_MAP["$config_fname"]="$desc"
    fi
    
    # Принудительно добавляем/обновляем ключ в MAP
    # Теперь, если пользователь указал -type myrouter, скрипт найдет его в MAP
    MAP["$config_fname"]="${config_fname}-"
    
    echo ">>> Маппинг обновлен: ключ '$config_fname' теперь доступен."
fi


# --- ПРОВЕРКИ ---
if [ -z "$TYPE" ]; then
    echo "Ошибка: Не указан тип (-type)."
    show_help
    exit 1
fi

# Если НЕ создаем диск, то файл обязателен
if [ -z "$CREATE_SIZE" ] && [ -z "$FILE" ]; then
    echo "Ошибка: Не указан файл образа (-disk). Если вы хотите создать пустой диск, используйте -create <размер>."
    show_help
    exit 1
fi

# Если не создаем диск, проверяем наличие файла
if [ -z "$CREATE_SIZE" ] && [ ! -f "$FILE" ]; then
    echo "Ошибка: Файл образа '$FILE' не найден."
    exit 1
fi

# Проверка файла иконки
if [ -n "$ICON_FILE" ]; then
    if [ ! -f "$ICON_FILE" ]; then
        echo "Ошибка: Файл иконки '$ICON_FILE' не найден."
        exit 1
    fi
fi

# Если создаем диск, имя (-name) обязательно, так как нет файла, откуда взять имя
if [ -n "$CREATE_SIZE" ] && [ -z "$CUSTOM_NAME" ]; then
    echo "Ошибка: При использовании -create необходимо указать имя через -name."
    exit 1
fi

if [ -n "$CD_ROM_FILE" ]; then
    if [ ! -f "$CD_ROM_FILE" ]; then
        echo "Ошибка: Файл ISO '$CD_ROM_FILE' не найден."
        exit 1
    fi
fi

PREFIX=${MAP[$TYPE]}

if [ -z "$PREFIX" ]; then
    echo "Ошибка: Тип '$TYPE' не найден в базе."
    echo "Используйте -h для списка доступных типов."
    exit 1
fi

# --- ГЕНЕРАЦИЯ ИМЕН ---
if [ -n "$CUSTOM_NAME" ]; then
    SUFFIX="$CUSTOM_NAME"
else
    # Сюда мы попадем только если CREATE_SIZE пуст, так как выше проверка
    SUFFIX=$(basename "$FILE" | sed 's/\.[^.]*$//')
fi

FOLDER_NAME="${PREFIX}${SUFFIX}"
FOLDER_NAME=$(echo "$FOLDER_NAME" | tr '[:upper:]' '[:lower:]')
TARGET_DIR="$BASE_DIR/$FOLDER_NAME"

TARGET_DISK_NAME=$(get_target_disk "$PREFIX")

# Вычисляем имя конфига на основе префикса (удаляем последний символ "-")
CONFIG_DST_NAME="${PREFIX%-}.yml"


# --- УСТАНОВКА ---
echo "--------------------------------------------------"
echo "Тип:          $TYPE"
echo "Префикс:      $PREFIX"
if [ -n "$CUSTOM_NAME" ]; then
    echo "Имя образа:   $CUSTOM_NAME (задано вручную)"
else
    echo "Имя образа:   $SUFFIX (взято из файла)"
fi
echo "Целевой диск: $TARGET_DISK_NAME (согласно таблице EVE)"
echo "Папка:        $TARGET_DIR"

if [ -n "$CREATE_SIZE" ]; then
    echo "Действие:     Создание диска ($CREATE_SIZE)"
elif [[ "$FILE" != *.qcow2 ]]; then
    echo "Действие:     Конвертация ($FILE -> qcow2)"
else
    echo "Действие:     Копирование из $FILE"
fi

if [ -n "$ICON_FILE" ]; then
    echo "Иконка:       $ICON_FILE -> $ICON_DEST"
fi

if [ -n "$CONFIG_FILE" ]; then
    echo "Конфиг:       Интегрирован в системные шаблоны ($CONFIG_DST_NAME)"
fi

if [ -n "$CD_ROM_FILE" ]; then
    echo "ISO:          $CD_ROM_FILE -> cdrom.iso"
fi
echo "--------------------------------------------------"

if [ -d "$TARGET_DIR" ]; then
    read -p "Папка уже существует. Перезаписать? (y/n) " -n 1 -r
    echo
    if [[ ! $REPLY =~ ^[Yy]$ ]]; then
        echo "Отмена."
        exit 1
    fi
else
    mkdir -p "$TARGET_DIR"
fi

if [ -n "$CREATE_SIZE" ]; then
    echo "Создание пустого диска размером $CREATE_SIZE..."
    qemu-img create -f qcow2 "$TARGET_DIR/$TARGET_DISK_NAME" "$CREATE_SIZE"
    if [ $? -ne 0 ]; then
        echo "Ошибка при создании диска qemu-img."
        exit 1
    fi
else
    # Проверяем расширение файла для решения о конвертации или копировании
    if [[ "$FILE" == *.qcow2 ]]; then
        echo "Копирование файла образа (исходный формат qcow2)..."
        cp "$FILE" "$TARGET_DIR/$TARGET_DISK_NAME"
    else
        echo "Конвертация образа в формат qcow2 (исходный файл: $FILE)..."
        # Конвертируем в qcow2. qemu-img сам попытается определить входящий формат.
        qemu-img convert -O qcow2 "$FILE" "$TARGET_DIR/$TARGET_DISK_NAME"
        if [ $? -ne 0 ]; then
            echo "Ошибка: Не удалось конвертировать диск."
            # Удаляем частично созданный файл, если он есть
            rm -f "$TARGET_DIR/$TARGET_DISK_NAME" 2>/dev/null
            exit 1
        fi
    fi
fi

if [ -n "$CD_ROM_FILE" ]; then
    echo "Копирование и переименование ISO файла..."
    cp "$CD_ROM_FILE" "$TARGET_DIR/cdrom.iso"
fi

if [ -n "$ICON_FILE" ]; then
    echo "Копирование иконки..."
    cp "$ICON_FILE" "$ICON_DEST"
fi

echo "Применение FixPermissions..."
$WRAPPER -a fixpermissions

echo "--------------------------------------------------"
echo "УСПЕШНО! Образ добавлен в '$FOLDER_NAME' как '$TARGET_DISK_NAME'"
