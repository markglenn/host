#!/bin/sh
# Stands in for `docker compose`. It keeps its arguments in a file next to the
# app's folder. It can't pull the image of the broken app, or start an app with
# a folder named unmountable. It also stands in for `docker`.
echo "$*" >> "../$(basename "$PWD").log"

# Lets a test have one version that can't be pulled
if [ -e ../unavailable ] && echo "$*" | grep -q " pull$"; then
  echo "manifest unknown"
  exit 1
fi

case "$*" in
  # What the real one said about a file, as this one can't read it
  *" config --variables "*) cat ../variables.json ;;
  *" config "*)
    if [ -e ../config.error ]; then
      cat ../config.error >&2
      exit 1
    fi
    sed "s|FOLDER|$PWD|g" ../config.json
    ;;
  "run "*" -delete")
    # As the root user of Docker, for a folder that Homeyard can't delete
    chmod -R u+rwx . && find . -mindepth 1 -delete
    ;;
  *"--project-name homeyard-broken"*" pull")
    echo '{"id":"Image broken","status":"Error","text":"Error"}'
    echo "pull access denied"
    exit 1
    ;;
  *" pull")
    echo '{"id":"a","parent_id":"Image working","status":"Working","text":"Downloading","percent":50}'
    echo '{"id":"b","parent_id":"Image working","status":"Working","text":"Pulling fs layer"}'
    echo '{"id":"a","parent_id":"Image working","status":"Done","text":"Pull complete","percent":100}'
    echo '{"id":"b","parent_id":"Image working","status":"Done","text":"Pull complete","percent":100}'
    ;;
  *" up "*)
    if grep -q unmountable docker-compose.yml; then
      echo "invalid mount config"
      exit 1
    fi
    ;;
esac
