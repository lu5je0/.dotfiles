# Run once before Docker restores containers. An early CCI timeout on any
# sensor leaves all CAMSS subdevices missing, including both rear cameras.
for attempt in {1..15}; do
  if [[ -c /dev/v4l-subdev0 ]]; then
    exit 0
  fi
  if (( attempt == 3 || attempt == 7 || attempt == 12 )); then
    for sensor in /sys/bus/i2c/devices/*-0010 /sys/bus/i2c/devices/*-001a; do
      [[ -r "$sensor/name" && ! -L "$sensor/driver" ]] || continue
      model=$(<"$sensor/name")
      case "$model:${sensor##*-}" in
        imx371:0010|imx376k:0010|imx519:001a) ;;
        *) continue ;;
      esac
      echo "Retrying unbound $model on ${sensor##*/}"
      echo "${sensor##*/}" > /sys/bus/i2c/drivers_probe || echo "$model probe failed"
    done
  fi
  sleep 1
done
# A missing camera must not prevent unrelated Docker workloads from starting.
echo "CAMSS devices unavailable after camera probe retries" >&2
exit 1
