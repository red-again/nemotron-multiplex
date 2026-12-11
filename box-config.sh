echo "--- os";   grep PRETTY_NAME /etc/os-release
echo "--- cpu";  nproc
echo "--- mem";  free -g | head -2
echo "--- disk"; df -h / | tail -1
echo "--- kvm";  ls -l /dev/kvm 2>&1
echo "--- docker";  docker version --format '{{.Server.Version}}' 2>&1
echo "--- docker group"; id -nG | tr ' ' '\n' | grep -x docker || echo "not in docker group"
echo "--- buildx";  docker buildx version 2>&1
echo "--- kind";    kind version 2>&1
echo "--- kubectl"; kubectl version --client 2>&1 | head -1
echo "--- go";      go version 2>&1
echo "--- git";     git --version 2>&1
echo "--- tools";   which jq envsubst curl 2>&1
echo "--- clusters"; kind get clusters 2>&1
