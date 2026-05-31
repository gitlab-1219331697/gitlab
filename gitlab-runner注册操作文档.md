# GitLab 全局 Runner 注册操作文档

## 一、概述

全局 Runner（Shared Runner）是注册在 GitLab 实例级别的 Runner，所有项目均可使用。本文档基于 Docker Compose 部署方式，记录完整的注册流程。

---

## 二、前提条件

| 条件 | 说明 |
|------|------|
| GitLab 实例 | 已通过 Docker Compose 正常运行 |
| Runner 镜像 | `gitlab/gitlab-runner:latest` |
| 注册 Token | 从 GitLab 管理后台获取 |
| Docker Socket | Runner 需挂载 `/var/run/docker.sock` 以支持 Docker executor |

---

## 三、获取注册 Token

1. 使用管理员账号登录 GitLab
2. 进入 **Admin Area** → **CI/CD** → **Runners**
3. 点击 **New instance runner**
4. 填写 Runner 描述、标签等，点击 **Create runner**
5. 页面会显示注册命令，其中包含 `--token` 参数，**此 Token 仅显示一次，务必记录**

示例 Token：`glrt-V3adCLJpL99TdLsNQAl7CG86MQp0OjEKdToxCw.01.120hxliu5`

---

## 四、Docker Compose 配置

### 4.1 完整 docker-compose.yml

```yaml
services:
  gitlab:
    image: gitlab/gitlab-ce:latest
    container_name: gitlab
    restart: always
    hostname: 192.168.56.1
    environment:
      GITLAB_OMNIBUS_CONFIG: |
        external_url 'http://192.168.56.1:8929'
        gitlab_rails['gitlab_shell_ssh_port'] = 2222
        gitlab_rails['initial_root_password'] = 'Password2024!'
    ports:
      - '8929:8929'
      - '2222:22'
    volumes:
      - ./data/gitlab/config:/etc/gitlab
      - ./data/gitlab/logs:/var/log/gitlab
      - ./data/gitlab/data:/var/opt/gitlab
      - gitlab-artifacts:/var/opt/gitlab/gitlab-rails/shared/artifacts
    shm_size: '2g'
    networks:
      - gitlab-net

  gitlab-runner:
    image: gitlab/gitlab-runner:latest
    container_name: gitlab-runner
    restart: always
    depends_on:
      - gitlab
    volumes:
      - ./data/gitlab-runner/config:/etc/gitlab-runner
      # CI 共享缓存卷：按各语言默认路径挂载，零侵入
      # Maven: /root/.m2/repository → ./data/ci-cache/maven
      # npm:   /root/.npm           → ./data/ci-cache/npm
      # pip:   /root/.cache/pip     → ./data/ci-cache/pip
      # Gradle: /root/.gradle/caches → ./data/ci-cache/gradle
      # Go:    /root/go/pkg/mod     → ./data/ci-cache/go
      # cache:  /cache              → ./data/ci-cache/cache  (Runner 默认缓存目录)
      # builds: /builds             → ./data/ci-cache/builds (Runner 默认构建目录)
      - ./data/ci-cache/maven:/root/.m2/repository
      - ./data/ci-cache/npm:/root/.npm
      - ./data/ci-cache/pip:/root/.cache/pip
      - ./data/ci-cache/gradle:/root/.gradle/caches
      - ./data/ci-cache/go:/root/go/pkg/mod
      - ./data/ci-cache/cache:/cache
      - ./data/ci-cache/builds:/builds
      - ./data/gitlab-runner/home:/home/gitlab-runner
      # Linux 需要挂载 Docker Socket：- /var/run/docker.sock:/var/run/docker.sock
      # Windows 下无需挂载，通过 DOCKER_HOST + --docker-host 以 TCP 方式连接 Docker
    environment:
      - CI_SERVER_URL=http://192.168.56.1:8929
      - DOCKER_HOST=tcp://host.docker.internal:2375
    entrypoint:
      - /bin/sh
      - -c
      - |
        # 动态获取宿主机上 ci-cache 的绝对路径（无需 docker CLI）：
        # 从 /proc/1/mountinfo 读取挂载信息，找到 /root/.m2/repository 的宿主机路径
        # 自动处理 Windows(Docker Desktop) / Linux 路径差异
        HOST_MAVEN=$$(awk '/ \/root\/.m2\/repository /{print $$4}' /proc/1/mountinfo)
        CACHE_BASE=$$(echo "$$HOST_MAVEN" | sed 's|/maven$$||')
        # Windows Docker Desktop: /Users/xxx → /host_mnt/c/Users/xxx
        # Linux: 路径已经是绝对路径，无需转换
        if echo "$$CACHE_BASE" | grep -q '^/Users/'; then
          CACHE_BASE="/host_mnt/c$$CACHE_BASE"
        fi
        echo "Detected CI_CACHE_DIR: $${CACHE_BASE}"
        gitlab-runner register --non-interactive \
          --url http://192.168.56.1:8929 \
          --token glrt-V3adCLJpL99TdLsNQAl7CG86MQp0OjEKdToxCw.01.120hxliu5 \
          --executor docker \
          --docker-image alpine:latest \
          --description 'docker-runner' \
          --docker-host tcp://host.docker.internal:2375 \
          --docker-network-mode gitlab_gitlab-net \
          --docker-volumes $${CACHE_BASE}/maven:/root/.m2/repository \
          --docker-volumes $${CACHE_BASE}/npm:/root/.npm \
          --docker-volumes $${CACHE_BASE}/pip:/root/.cache/pip \
          --docker-volumes $${CACHE_BASE}/gradle:/root/.gradle/caches \
          --docker-volumes $${CACHE_BASE}/go:/root/go/pkg/mod \
          --docker-volumes $${CACHE_BASE}/cache:/cache \
          --docker-volumes $${CACHE_BASE}/builds:/builds &&
        gitlab-runner run
    networks:
      - gitlab-net

networks:
  gitlab-net:
    driver: bridge

volumes:
  gitlab-artifacts:
```

> 💡 **动态路径原理**：entrypoint 脚本从 `/proc/1/mountinfo` 读取 Runner 容器自身的挂载信息，自动解析出 `ci-cache` 在宿主机上的绝对路径，无需硬编码。Windows Docker Desktop 下自动添加 `/host_mnt/c` 前缀，Linux 下直接使用原始路径。换机器、换目录零配置即可工作。

> 💡 **孤儿卷消除**：`/cache` 和 `/builds` 也改为 bind mount 到 `./data/ci-cache/` 下，避免 Runner 创建不透明的 named volume（如 `runner-xxx-cache-xxx`），所有数据集中管理、一目了然。

### 4.2 关键配置说明

| 配置项 | 说明 |
|--------|------|
| `--non-interactive` | ⚠️ **必须添加**，否则非交互环境下会报 `PANIC: Unexpected EOF` |
| `--url` | GitLab 实例地址，需与 `external_url` 一致 |
| `--token` | 第三步获取的注册 Token |
| `--executor docker` | 使用 Docker 执行器，每个 CI 作业在独立容器中运行 |
| `--docker-image alpine:latest` | 默认镜像，CI 作业中可通过 `image` 字段覆盖 |
| `--docker-host tcp://host.docker.internal:2375` | ⚠️ **Windows 必须指定**，通过 TCP 连接宿主机 Docker，而非挂载 Socket |
| `--docker-volumes $${CACHE_BASE}/xxx:/xxx` 等 | ⚠️ 动态获取宿主机路径后挂载，零硬编码，CI 脚本无需任何缓存配置即可生效 |
| Docker Socket 挂载 | Linux 需要 `/var/run/docker.sock:/var/run/docker.sock`；Windows 无需挂载，通过 `--docker-host` TCP 连接 |
| `gitlab-runner run` | 注册完成后启动 Runner 服务，必须放在 `&&` 之后 |

### 4.3 Windows 与 Linux 差异对照

| 配置项 | Linux | Windows Docker Desktop |
|--------|-------|------------------------|
| Docker Socket 挂载 | `/var/run/docker.sock:/var/run/docker.sock` | ⚠️ 无需挂载，宿主机不存在该路径 |
| `--docker-volumes` | Socket + 各语言默认路径（如 `/root/.m2/repository`、`/root/.npm` 等） | 各语言默认路径（无需 Socket，通过 `--docker-host` 连接） |
| `--docker-host` | 可不指定 | ⚠️ **必须指定** `tcp://host.docker.internal:2375` |
| Docker Desktop 设置 | — | 需开启 **Expose daemon on tcp://localhost:2375 without TLS** |

> ⚠️ **Windows 下 `/var/run/docker.sock` 挂载说明**：Windows 宿主机上不存在 `/var/run/docker.sock` 路径，即使 docker-compose.yml 中写了 `- /var/run/docker.sock:/var/run/docker.sock`，Docker Compose 也会**静默忽略**该挂载，不会报错但也不会生效。Runner 之所以能正常工作，是因为已通过 `DOCKER_HOST` 环境变量和 `--docker-host` 参数以 TCP 方式连接宿主机 Docker。因此 Windows 下应注释掉该挂载，避免产生误导。

> ⚠️ Windows Docker Desktop 需在 **Settings → General** 中勾选 **Expose daemon on tcp://localhost:2375 without TLS**，否则 Runner 无法通过 TCP 连接 Docker。

---

## 五、启动与验证

### 5.1 启动 Runner

```bash
docker compose up -d gitlab-runner
```

### 5.2 查看日志验证

```bash
docker logs gitlab-runner
```

**成功标志**：

```
Runner registered successfully. Feel free to start it, but if it's running already the config should be automatically reloaded!
Starting multi-runner from /etc/gitlab-runner/config.toml...
```

### 5.3 管理后台验证

进入 **Admin Area** → **CI/CD** → **Runners**，确认：

- 状态为 **Online** ✅
- 类型为 **Instance**（全局共享）
- Runner 版本号正确显示

---

## 六、在 Maven 工程中使用

Runner 默认镜像是 `alpine`，不包含 Maven/JDK。在项目的 `.gitlab-ci.yml` 中指定 Maven 镜像即可，**无需任何缓存配置**：

```yaml
stages:
  - build

maven-build:
  stage: build
  image: maven:3.9-eclipse-temurin-17
  script:
    - mvn clean package
  artifacts:
    paths:
      - target/*.jar
```

### CI 共享缓存说明

Runner 通过 `--docker-volumes` 按各语言默认缓存路径挂载卷，**零侵入**——CI 脚本无需任何缓存配置，语言原生行为自动生效：

| 语言 | 容器内默认路径 | 宿主机路径 | CI 脚本配置 |
|------|---------------|-----------|------------|
| **Maven** | `/root/.m2/repository` | `./data/ci-cache/maven/` | 无需配置 |
| **Node/npm** | `/root/.npm` | `./data/ci-cache/npm/` | 无需配置 |
| **Python/pip** | `/root/.cache/pip` | `./data/ci-cache/pip/` | 无需配置 |
| **Gradle** | `/root/.gradle/caches` | `./data/ci-cache/gradle/` | 无需配置 |
| **Go** | `/root/go/pkg/mod` | `./data/ci-cache/go/` | 无需配置 |
| **Runner 缓存** | `/cache` | `./data/ci-cache/cache/` | 无需配置 |
| **Runner 构建** | `/builds` | `./data/ci-cache/builds/` | 无需配置 |

### 缓存可见性操作

```bash
# 查看所有缓存
ls ./data/ci-cache/

# 查看某语言缓存大小
du -sh ./data/ci-cache/maven/
du -sh ./data/ci-cache/npm/

# 查看缓存包数量
find ./data/ci-cache/maven/ -name '*.jar' | wc -l
find ./data/ci-cache/npm/ -name '*.tgz' | wc -l

# 清理某语言缓存
rm -rf ./data/ci-cache/maven/*

# 清理全部缓存
rm -rf ./data/ci-cache/*
```

---

## 七、常见问题

| 问题 | 原因 | 解决方案 |
|------|------|----------|
| `PANIC: Unexpected EOF` | 缺少 `--non-interactive` 参数 | register 命令添加 `--non-interactive` |
| Runner 注册后重启重复注册 | entrypoint 每次启动都执行 register | 注册成功后可移除 entrypoint，改用默认入口；或确保 config 已持久化到 volume |
| CI 作业中无法使用 Docker | 未配置 Docker 连接 | Windows：添加 `--docker-host tcp://host.docker.internal:2375`；Linux：添加 `--docker-volumes /var/run/docker.sock:/var/run/docker.sock` |
| Maven 工程构建失败 | 默认镜像 alpine 无 JDK/Maven | 在 `.gitlab-ci.yml` 中通过 `image` 指定 maven 镜像 |
| 出现 `runner-xxx-cache-xxx` 孤儿卷 | `/cache` 和 `/builds` 未 bind mount，Runner 自动创建 named volume | 将 `/cache` 和 `/builds` 也 bind mount 到 `./data/ci-cache/` 下 |
| `request_concurrency` 警告 | 默认并发请求数为 1 | 在 `config.toml` 中设置 `request_concurrency = 4` |

---

## 八、注册后配置（可选）

注册成功后，建议在 GitLab 管理后台对 Runner 进行以下配置：

1. **启用 Runner 保护**：仅保护分支可使用
2. **设置标签（Tags）**：便于项目按标签选择 Runner
3. **调整并发数**：编辑 `config.toml` 中的 `concurrent` 和 `request_concurrency`

### config.toml 文件位置

| 位置 | 路径 |
|------|------|
| **容器内** | `/etc/gitlab-runner/config.toml` |
| **宿主机** | `./data/gitlab-runner/config/config.toml` |

> 通过 docker-compose.yml 中的 volume 映射 `./data/gitlab-runner/config:/etc/gitlab-runner`，宿主机与容器内文件同步。

### config.toml 参数说明

```toml
concurrent = 1                    # 全局最大并发作业数，即同时可运行的 CI 作业数量
check_interval = 0                # 检查新作业的间隔（秒），0 表示使用 GitLab 默认值（3秒）
shutdown_timeout = 0              # 优雅关闭超时时间（秒），0 表示使用默认值

[session_server]
  session_timeout = 1800          # 会话超时时间（秒），用于交互式终端

[[runners]]
  name = "docker-runner"          # Runner 名称，在管理后台显示
  url = "http://192.168.56.1:8929"  # GitLab 实例地址
  id = 2                          # Runner ID，由 GitLab 自动分配
  token = "glrt-..."              # 认证 Token，注册时自动生成
  token_obtained_at = ...         # Token 获取时间
  token_expires_at = ...          # Token 过期时间（0001 表示永不过期）
  executor = "docker"             # 执行器类型，docker 表示每个作业在独立容器中运行

  [runners.cache]
    MaxUploadedArchiveSize = 0    # 缓存归档最大大小（字节），0 表示无限制
    [runners.cache.s3]            # S3 缓存配置（未配置）
    [runners.cache.gcs]           # GCS 缓存配置（未配置）
    [runners.cache.azure]         # Azure 缓存配置（未配置）

  [runners.docker]
    host = "tcp://host.docker.internal:2375"  # Docker 守护进程地址
    tls_verify = false            # 是否验证 Docker TLS 证书
    image = "alpine:latest"       # 默认 Docker 镜像，CI 作业中可通过 image 字段覆盖
    privileged = false            # 是否以特权模式运行容器（Docker-in-Docker 需设为 true）
    disable_entrypoint_overwrite = false  # 是否禁止覆盖容器入口点
    oom_kill_disable = false      # 是否禁用 OOM Killer
    disable_cache = false         # 是否禁用缓存
    volumes = ["/host_mnt/c/Users/xxx/data/ci-cache/maven:/root/.m2/repository", ..., "/host_mnt/c/Users/xxx/data/ci-cache/cache:/cache", "/host_mnt/c/Users/xxx/data/ci-cache/builds:/builds"]  # 动态路径挂载，零硬编码；/cache 和 /builds 也用 bind mount，消除孤儿卷
    volume_keep = false           # 容器删除后是否保留卷
    shm_size = 0                  # /dev/shm 大小（字节），0 表示使用默认值
    network_mtu = 0               # 网络 MTU 值，0 表示使用默认值
```

### 常用调整项

| 参数 | 默认值 | 建议值 | 说明 |
|------|--------|--------|------|
| `concurrent` | 1 | 4~10 | 根据服务器资源调整，控制同时运行的作业数 |
| `privileged` | false | true（如需 DinD） | Docker-in-Docker 构建需设为 true |
| `image` | alpine:latest | 按需修改 | 修改默认镜像，或在 `.gitlab-ci.yml` 中覆盖 |
| `volumes` | `["/cache"]` | `["$CACHE_BASE/maven:/root/.m2/repository", ..., "$CACHE_BASE/cache:/cache", "$CACHE_BASE/builds:/builds"]` | 动态路径挂载，零硬编码；/cache 和 /builds 也用 bind mount，消除孤儿卷 |

> ⚠️ 修改 config.toml 后需重启 Runner 容器：`docker restart gitlab-runner`
