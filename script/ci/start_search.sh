#!/usr/bin/env bash
# Starts a disposable, single-node Elasticsearch or OpenSearch container on
# 127.0.0.1:9200 and waits until it answers:
#
#   script/ci/start_search.sh opensearchproject/opensearch:2
#
# A workflow step rather than a job service, because a job whose service
# doesn't start ends before it can report that the check is blocked. CI only:
# the runner, and the container with it, is thrown away.
set -euo pipefail

image=${1:?Usage: start_search.sh IMAGE}
name=verification-search

# Each server refuses to start with a setting it doesn't know.
case $image in
  *opensearch*)
    settings=(--env DISABLE_INSTALL_DEMO_CONFIG=true --env DISABLE_SECURITY_PLUGIN=true --env "OPENSEARCH_JAVA_OPTS=-Xms512m -Xmx512m") ;;
  *elasticsearch*)
    settings=(--env xpack.security.enabled=false --env "ES_JAVA_OPTS=-Xms512m -Xmx512m") ;;
  *)
    echo "Neither an Elasticsearch nor an OpenSearch image: $image"
    exit 2 ;;
esac

docker run --detach --name "$name" --publish 127.0.0.1:9200:9200 --env discovery.type=single-node "${settings[@]}" "$image"

for _ in $(seq 60); do
  if curl --fail --silent --max-time 5 "http://127.0.0.1:9200/_cluster/health?wait_for_status=yellow&timeout=2s"; then
    echo
    curl --fail --silent http://127.0.0.1:9200/
    exit 0
  fi
  sleep 2
done

echo "$image did not answer within two minutes"
docker logs --tail 50 "$name"
exit 1
