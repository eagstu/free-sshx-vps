#!/bin/bash
set -e

echo "================================"
echo " Ubuntu 24.04 - Docker-in-Docker"
echo "================================"

mkdir -p /var/run /var/lib/docker

# ---------------------------------------------------------------
# Alguns hosts (ex.: Render) executam o container SEM modo
# privilegiado e bloqueiam namespaces (CAP_SYS_ADMIN / seccomp).
# Nesse caso o dockerd raiz falha com:
#   "failed to register layer: unshare: operation not permitted"
# Estrategia:
#   1) Se conseguirmos criar mount namespace -> dockerd raiz (vfs).
#   2) Senao, se user namespaces sem privilegeio funcionarem
#      -> dockerd rootless (dockerd-rootless.sh).
#   3) Senao, avisar e continuar sem Docker (a app SSHX segue no ar).
# ---------------------------------------------------------------

MODE="none"

if unshare -m true 2>/dev/null; then
    MODE="root"
elif unshare -U true 2>/dev/null && command -v dockerd-rootless.sh >/dev/null 2>&1; then
    MODE="rootless"
fi

start_root_dockerd() {
    echo "[Docker] Starting root dockerd (vfs)..."
    dockerd \
        --host=unix:///var/run/docker.sock \
        --data-root=/var/lib/docker \
        --storage-driver=vfs \
        --iptables=false \
        --ip6tables=false \
        --bridge=none \
        --ip-forward=false \
        --ip-masq=false \
        &
    export DOCKER_HOST=unix:///var/run/docker.sock
}

start_rootless_dockerd() {
    echo "[Docker] Starting rootless dockerd..."
    export XDG_RUNTIME_DIR=/run/user/1000
    export DOCKER_HOST=unix:///run/user/1000/docker.sock
    mkdir -p "$XDG_RUNTIME_DIR"
    chown ubuntu:ubuntu "$XDG_RUNTIME_DIR"
    chmod 700 "$XDG_RUNTIME_DIR"
    # Garante subuid/subgid para o usuario ubuntu
    grep -q '^ubuntu:' /etc/subuid 2>/dev/null || \
        usermod --add-subuids 100000-165535 --add-subgids 100000-165535 ubuntu || true
    su -s /bin/bash ubuntu -c "exec dockerd-rootless.sh --force" &
}

case "$MODE" in
    root)     start_root_dockerd ;;
    rootless) start_rootless_dockerd ;;
    *)
        echo "[Docker] AVISO: este host nao permite namespaces (root nem rootless)."
        echo "[Docker] O Docker Engine nao podera rodar aqui. Opcoes:"
        echo "         - Use um host que permita --privileged (ex.: sua propria VPS)."
        echo "         - Aponte o docker CLI para um daemon remoto:"
        echo "           export DOCKER_HOST=ssh://usuario@seu-servidor"
        echo "[Docker] Continuando sem Docker para manter a app no ar..."
        exec node index.js
        ;;
esac

DOCKER_PID=$!

echo "[Docker] Waiting for Docker Engine..."

READY=0

for i in $(seq 1 90); do
    if docker info >/dev/null 2>&1; then
        READY=1
        break
    fi

    if ! kill -0 "$DOCKER_PID" 2>/dev/null; then
        echo "[Docker] Daemon exited."
        break
    fi

    sleep 1
done

if [ "$READY" -ne 1 ]; then
    echo "[Docker] Docker Engine nao ficou pronto. A app continua sem Docker."
    exec node index.js
fi

echo "[Docker] Engine ready!"

docker version || true
docker compose version || true

echo "[Application] Starting Node.js..."

exec node index.js
