#!/bin/sh
# Stands in for `docker compose`. It keeps its arguments in a file next to the
# app's folder, and can't pull the image of the broken app.
echo "$*" >> "../$(basename "$PWD").log"

case "$*" in
  *"--project-name host-broken"*" pull")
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
esac
