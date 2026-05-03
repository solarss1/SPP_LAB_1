# Java + PARCS Word Count on Azure

Проєкт реалізує задачу `Word Count` у двох варіантах:

1. **Послідовна Java-версія** — для базового порівняння часу виконання.
2. **PARCS-Java версія** — паралельна MapReduce-подібна схема: головна програма ділить текст на частини, воркери рахують частоти слів, після чого master об'єднує результати.

Проєкт призначений для лабораторної роботи з хмарних обчислень: розгортання PARCS у хмарі, запуск послідовного й паралельного алгоритмів та порівняння часу виконання для різної кількості воркерів.


### Примітка щодо `deploy-azure.sh`

Скрипт виводить часові мітки для кожного етапу. Найдовші етапи: реєстрація Azure Resource Providers, створення VM та виконання `az vm run-command invoke`. Для діагностики можна запустити:

```bash
DEBUG=1 ./scripts/deploy-azure.sh
```

Якщо скрипт перервано, його можна запускати повторно: він пропускає вже створені VM, VNet та NSG.

## Структура

```text
src/
  Main.java                  # PARCS master
  WordCountWorker.java       # PARCS worker
  WordCountSequential.java   # послідовна версія
  WordCountUtil.java         # спільні функції
scripts/
  download_parcs.py          # кросплатформне завантаження PARCS jar-файлів
  start_local_parcs.py       # локальний daemon + hosts-server
  stop_local_parcs.py        # зупинка локального PARCS
  generate_input.py          # генерація великого input-файлу для тестів
  deploy-azure.sh            # Azure deploy для Ubuntu/macOS/Git Bash
  deploy-azure.ps1           # Azure deploy для Windows PowerShell
  destroy-azure.sh           # видалення Azure resource group
  destroy-azure.ps1          # видалення Azure resource group з PowerShell
Makefile
input.txt
```

Усі build/runtime артефакти зберігаються в `out/`:

```text
out/
  lib/                       # parcs.jar, Daemon.jar, TCPHostsServer.jar
  classes/                   # класи PARCS-версії
  seqclasses/                # класи послідовної версії
  runtime/                   # server, hosts.list, pid-файли
  logs/                      # daemon.log, hosts-server.log
  WordCountParcs.jar
  WordCountSequential.jar
  sequential_result.txt
  parcs_result.txt
```

## Вимоги

Потрібні:

- Java JDK 8+;
- GNU Make;
- Python 3;
- для Azure-розгортання — Azure CLI.

На Windows найпростіше використовувати **Git Bash** або **PowerShell + GNU Make**. Команди з параметрами краще запускати у формі:

```bash
make run-parcs WORKERS=2
```

а не:

```bash
WORKERS=2 make run-parcs
```

бо другий варіант є Unix shell-синтаксисом і не працює у звичайному PowerShell.

## Build

Зібрати все:

```bash
make all
```

Завантажити всі PARCS-залежності:

```bash
make deps
```

Окремо завантажити тільки бібліотеку PARCS для компіляції:

```bash
make parcs-lib
```

Окремо завантажити runtime jar-файли:

```bash
make parcs-runtime
```

Ці команди завантажують у `out/lib/`:

```text
out/lib/parcs.jar
out/lib/Daemon.jar
out/lib/TCPHostsServer.jar
```

Завантаження виконується через `scripts/download_parcs.py`, тому воно не залежить від `curl` або `wget` і має працювати як на Ubuntu, так і на Windows.

## Запуск послідовної версії

```bash
make run-seq
```

Результат буде в:

```text
out/sequential_result.txt
```

Для іншого input-файлу:

```bash
make run-seq INPUT=input_large.txt
```

## Локальний запуск PARCS

Запустити локальний daemon і hosts-server:

```bash
make start-local-parcs
```

Запустити PARCS-версію:

```bash
make run-parcs WORKERS=2
```

Результат буде в:

```text
out/parcs_result.txt
```

Переглянути логи:

```bash
make logs-local-parcs
```

Зупинити локальний PARCS:

```bash
make stop-local-parcs
```

## Чому PARCS локально може бути повільнішим за послідовну версію

Це нормально для малого input-файлу.

PARCS має додаткові витрати:

- запуск і підтримка daemon/hosts-server;
- створення point/channel;
- передача частин тексту між процесами;
- серіалізація/десеріалізація `HashMap`;
- очікування відповідей від воркерів;
- reduce-фаза на master-вузлі.

Для маленького `input.txt` ці накладні витрати більші, ніж сама робота з підрахунку слів. Тому послідовна версія часто буде швидшою.

Щоб побачити коректніше порівняння, треба використовувати більший файл:

```bash
make generate-large-input
make run-seq INPUT=input_large.txt
make start-local-parcs
make run-parcs INPUT=input_large.txt WORKERS=2
make run-parcs INPUT=input_large.txt WORKERS=4
```

Але навіть на одній локальній машині PARCS не завжди буде швидшим, бо всі процеси ділять ті самі CPU, RAM і I/O. Основний сенс PARCS — запуск на кількох вузлах, наприклад в Azure, де daemon-и працюють на окремих VM.

## Azure deployment

### Ubuntu/macOS/Git Bash

```bash
chmod +x scripts/deploy-azure.sh
./scripts/deploy-azure.sh
```

### Windows PowerShell

```powershell
.\scripts\deploy-azure.ps1
```

Скрипт створює resource group, virtual network, VM для hosts-server, VM для app і кілька daemon VM. Після розгортання потрібно зайти на app VM і запустити:

```bash
cd ~/wordcount-parcs
make run-seq
make run-parcs WORKERS=2
```

Для Azure в `out/runtime/server` має бути private IP hosts-server VM. Deploy-скрипт має створити цей файл автоматично. Якщо треба зробити вручну:

```bash
echo 10.10.1.4 > out/runtime/server
make run-parcs WORKERS=2
```

## Типові проблеми

### `server file not found`

PARCS читає файл `server` з поточної робочої директорії. У цьому проєкті PARCS запускається з `out/runtime`, тому файл має бути тут:

```text
out/runtime/server
```

Для локального запуску він створюється командою:

```bash
make start-local-parcs
```

Для Azure там має бути private IP hosts-server VM.

### `TCP hosts server is not responding on 127.0.0.1:3333`

Файл `server` містить `127.0.0.1`, але локальний hosts-server не запущений. Запусти:

```bash
make start-local-parcs
make run-parcs WORKERS=2
```

Або, якщо це Azure, заміни `127.0.0.1` на private IP hosts-server VM.

### `zip file is empty`

Це означає, що один із jar-файлів завантажився некоректно. Очистити й завантажити заново:

```bash
make clean-all
make deps
make all
```

## Видалення Azure-ресурсів, щоб не витрачати гроші

Найпростіше видалити всю resource group.

Ubuntu/macOS/Git Bash:

```bash
./scripts/destroy-azure.sh
```

Windows PowerShell:

```powershell
.\scripts\destroy-azure.ps1
```

Або напряму через Azure CLI:

```bash
az group delete --name parcs-java-rg --yes --no-wait
```

Після цього Azure видалить VM, диски, мережі, IP-адреси та інші ресурси в цій resource group.

### Важливе виправлення про `WordCountParcs.jar`

PARCS читає файл `server` з поточної директорії, тому запуск виконується з `out/runtime`. Крім того, рядок у коді:

```java
curtask.addJarFile("WordCountParcs.jar");
```

означає, що під час створення PARCS-point бібліотека намагається знайти `WordCountParcs.jar` саме у поточній директорії процесу. Тому `Makefile` автоматично копіює зібраний `out/WordCountParcs.jar` у `out/runtime/WordCountParcs.jar` перед запуском. Це виправляє помилку:

```text
java.io.FileNotFoundException: WordCountParcs.jar (No such file or directory)
```


## Azure region / VM size notes

The deployment scripts support both `REGION` and `LOCATION` variables. For Bash, this works:

```bash
REGION=uksouth VM_SIZE=Standard_B2s ./scripts/deploy-azure.sh
```

Internally the script maps `REGION` to Azure `LOCATION`. If Azure returns `SkuNotAvailable`, choose another region or VM size, for example:

```bash
REGION=uksouth VM_SIZE=Standard_D2s_v5 ./scripts/deploy-azure.sh
REGION=northeurope VM_SIZE=Standard_B2s ./scripts/deploy-azure.sh
```


## Azure VM size fallback

Azure sometimes refuses a VM size in a specific region with `SkuNotAvailable`. The deployment scripts now check VM SKU availability before creating resources and can automatically select another size/region.

Examples:

```bash
REGION=uksouth VM_SIZE=Standard_D2s_v5 ./scripts/deploy-azure.sh
REGIONS="northeurope swedencentral germanywestcentral francecentral" VM_SIZES="Standard_D2s_v5 Standard_D2s_v4 Standard_B2ms" ./scripts/deploy-azure.sh
```

PowerShell:

```powershell
$env:REGIONS="northeurope swedencentral germanywestcentral francecentral"
$env:VM_SIZES="Standard_D2s_v5 Standard_D2s_v4 Standard_B2ms"
./scripts/deploy-azure.ps1
```

## Cheapest available Azure VMs

By default the Azure deployment scripts now use `VM_SIZE=auto`. This means they try small low-cost VM sizes first and select the first size that is available for the selected subscription and region.

Default order:

```text
Standard_B1ls -> Standard_B1s -> Standard_B1ms -> Standard_B2s -> Standard_B2ms -> Standard_D2s_v5 -> Standard_D2s_v4
```

Default run:

```bash
./scripts/deploy-azure.sh
```

Custom region list with automatic cheapest-size selection:

```bash
VM_SIZE=auto REGIONS="uksouth northeurope swedencentral germanywestcentral francecentral" ./scripts/deploy-azure.sh
```

PowerShell:

```powershell
$env:VM_SIZE="auto"
$env:REGIONS="uksouth northeurope swedencentral germanywestcentral francecentral"
./scripts/deploy-azure.ps1
```

If a very small VM such as `Standard_B1ls` is too weak for Java/PARCS in your subscription, override the list:

```bash
VM_SIZES="Standard_B1s Standard_B1ms Standard_B2s Standard_B2ms Standard_D2s_v5" ./scripts/deploy-azure.sh
```

## Removing NetworkWatcherRG

Azure can automatically create a separate resource group named `NetworkWatcherRG`. The destroy scripts now remove both the main project resource group and `NetworkWatcherRG` by default:

```bash
./scripts/destroy-azure.sh
```

PowerShell:

```powershell
./scripts/destroy-azure.ps1
```

To keep `NetworkWatcherRG`, run:

```bash
DELETE_NETWORK_WATCHER_RG=0 ./scripts/destroy-azure.sh
```


### Low quota / student subscription mode

Some Azure subscriptions have a very small regional vCPU quota. For example, if the only VM size that works is `Standard_D2s_v4`, then each VM uses 2 vCPUs. A 4-core quota is enough for only two such VMs. In that case, deploy PARCS with one daemon and run the application on the hosts-server VM:

```bash
APP_ON_HOSTS=1 \
DAEMON_COUNT=1 \
VM_SIZE=auto \
REGIONS="northeurope uksouth francecentral swedencentral" \
VM_SIZES="Standard_D1_v2 Standard_DS1_v2 Standard_F1 Standard_A1_v2 Standard_B1ms Standard_B2s Standard_D2s_v4" \
./scripts/deploy-azure.sh
```

This creates two VMs instead of three: `hosts-server` also acts as the application machine, and `daemon-1` acts as the PARCS worker. If you need two daemon VMs plus a separate app VM, increase the regional core quota or use a region where 1-core SKUs are available.

## Project file copying during Azure deployment

The deployment scripts copy the whole project directory to every created VM:

```text
~/wordcount-parcs
```

This is done on:

```text
hosts-server
all daemon-* VMs
app VM, unless APP_ON_HOSTS=1
```

The application is built only on the application VM. If `APP_ON_HOSTS=1`, the application VM is `hosts-server`; otherwise it is the separate `app` VM.

After deployment, connect to the application VM printed by the script:

```bash
ssh azureuser@APPLICATION_PUBLIC_IP
cd ~/wordcount-parcs
```

Then run:

```bash
make run-seq
make run-parcs WORKERS=<TOTAL_PARCS_WORKER_SLOTS>
```

The script prints the exact recommended `make run-parcs` command at the end of deployment.

## Multiple PARCS workers on one daemon VM

Azure student/free subscriptions often have very low vCPU quotas. To avoid creating many VMs, the deployment supports several logical PARCS worker slots on one daemon VM.

Use:

```bash
WORKERS_PER_DAEMON=2
```

or any other positive integer. The script does not start multiple `Daemon.jar` processes on the same VM. Instead, it repeats the daemon private IP in `hosts.list`, so the PARCS hosts-server may schedule multiple PARCS points to the same daemon machine.

Example for a low-quota subscription:

```bash
APP_ON_HOSTS=1 \
DAEMON_COUNT=1 \
WORKERS_PER_DAEMON=2 \
VM_SIZE=auto \
REGIONS="northeurope uksouth francecentral swedencentral" \
VM_SIZES="Standard_D1_v2 Standard_DS1_v2 Standard_F1 Standard_A1_v2 Standard_B1ms Standard_B2s Standard_D2s_v4" \
./scripts/deploy-azure.sh
```

This creates only two VMs:

```text
hosts-server = PARCS hosts-server + application
daemon-1     = PARCS daemon VM with 2 logical worker slots
```

Then run on the application VM:

```bash
cd ~/wordcount-parcs
make run-seq
make run-parcs WORKERS=2
```

For local testing, the same idea is supported by `start-local-parcs.py`:

```bash
WORKERS_PER_DAEMON=4 make start-local-parcs
make run-parcs WORKERS=4
```

## Fix: project upload to Azure VMs

Older versions of `deploy-azure.sh` embedded the whole project archive as a Base64 string inside `az vm run-command invoke`. This can fail with:

```text
/usr/bin/az: Argument list too long
```

The current version avoids this by:

1. creating a local `tar.gz` archive without `out/`, `.git/`, or `*.zip` files;
2. installing base packages on the VM using a short `az vm run-command` script;
3. waiting for SSH to become available;
4. uploading the archive via `scp`;
5. extracting it into `~/wordcount-parcs` on the VM.

If the deployment failed at the copying stage, you usually do **not** need to delete the resource group. Re-run the updated deploy script; it will reuse the already created VMs and copy the project again.

## Troubleshooting: Permission denied or `error while writing .class`

Azure `run-command` runs as root. If a previous deployment built the project as root,
`out/` can become root-owned. Fix it on the application VM:

```bash
cd /home/azureuser/wordcount-parcs
sudo chown -R azureuser:azureuser /home/azureuser/wordcount-parcs
make clean
make run-seq
make run-parcs WORKERS=2
```

From v25, the deploy script builds the project as `azureuser` and also fixes ownership
after deployment.
