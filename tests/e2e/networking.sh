#!/usr/bin/env bash
# shellcheck shell=bash disable=SC2016,SC2086
# E2E checks: networking. Sourced by tests/e2e.sh; do not run directly.

# ===================================================================== checks: networking
t_network_default_bridge_container_gets_a_reachable_ip() {
  sleeper e2e-b1; sleeper e2e-b2
  local ip; ip=$(insp e2e-b2 '{{.NetworkSettings.IPAddress}}')
  nonempty "$ip" bridge-ip
  exit_is 0 d exec e2e-b1 ping -c 1 -W 3 "$ip"
}
t_network_bridge_container_can_reach_the_internet() { exit_is 0 d run --rm "$IMG" wget -q -T 15 -O /dev/null http://example.com; }
t_network_host_mode_container_can_reach_the_internet() { exit_is 0 d run --rm --network host "$IMG" wget -q -T 15 -O /dev/null http://example.com; }
t_network_bridge_interface_is_removed_after_the_container_is_removed() {
  local links='ip -o link show | grep -c "v[0-9a-f]*-0" || true'
  sleeper e2e-ncleanup
  # while the container lives its peer interface is visible to the host namespace
  local before; before=$(d run --rm --network host "$IMG" sh -c "$links")
  [ "$before" -ge 1 ] || { echo "no bridge peer interface seen while the container ran"; return 1; }
  d rm -f e2e-ncleanup >/dev/null
  # Linux reclaims the namespace and its peer asynchronously.
  wait_for 10 sh -c "[ \"\$('$DOCKER' run --rm --network host '$IMG' sh -c '$links')\" -lt $before ]"
}
t_network_create_inspect_and_remove() {
  d network create e2e-n1 --subnet 172.30.10.0/24 >/dev/null
  has "$(d network ls --format '{{.Name}}')" e2e-n1
  eq "$(d network inspect -f '{{(index .IPAM.Config 0).Subnet}}' e2e-n1)" 172.30.10.0/24
  d network rm e2e-n1 >/dev/null
  fails d network inspect e2e-n1
}
t_dns_lookup_by_container_name_works_on_a_user_network() {
  d network create e2e-n2 >/dev/null
  serve e2e-web --network e2e-n2
  sleeper e2e-cli --network e2e-n2
  wait_for 20 d exec e2e-cli wget -qO- http://e2e-web
  eq "$(d exec e2e-cli wget -qO- http://e2e-web)" hi
}
t_network_alias_resolves_to_the_container() {
  d network create e2e-n3 >/dev/null
  serve e2e-ali --network e2e-n3 --network-alias api
  sleeper e2e-alc --network e2e-n3
  wait_for 20 d exec e2e-alc wget -qO- http://api
  eq "$(d exec e2e-alc wget -qO- http://api)" hi
}
# The name has to be there before the process is: some programs look themselves up once, and quit when that fails.
# Starts overlap, because a busy guest is what made the gap long enough to lose.
t_network_container_finds_its_own_alias_as_its_first_act() {
  local w; for w in 1 2 3 4 5; do d network create --internal "e2e-self$w" >/dev/null; done
  for w in 1 2 3 4 5; do
    (for _ in $(seq 1 20); do
      d run --rm --network "e2e-self$w" --network-alias self "$IMG" sh -c 'nslookup -type=a self. 2>&1 | grep -qE "^Address: [0-9.]+$" && echo found || echo missing'
    done) >"$E2E_BASE/self$w" 2>&1 &
  done
  wait
  eq "$(cat "$E2E_BASE"/self[1-5] | sort | uniq -c | tr -s ' ')" " 100 found"
}
# The new container starts while the old one, which had its address, is still being removed.
take_over() { d run -d --name "$1" --network e2e-take --ip 172.31.21.9 "$IMG" sleep 60 || { d rm -f "$1"; return 1; }; }
t_network_container_that_takes_over_an_address_keeps_its_name() {
  d network create --subnet 172.31.21.0/24 e2e-take >/dev/null
  local i; for i in $(seq 1 15); do
    d run -d --rm --name "e2e-old$i" --network e2e-take --ip 172.31.21.9 "$IMG" sleep 60 >/dev/null
    d kill "e2e-old$i" >/dev/null
    wait_for 5 take_over "e2e-new$i"
    sleep 0.1
    has "$(d exec "e2e-new$i" nslookup -type=a "e2e-new$i." 2>&1)" "Address: 172.31.21.9"
    d rm -f "e2e-new$i" >/dev/null
  done
}
t_network_connect_and_disconnect_a_running_container() {
  d network create e2e-n4 >/dev/null
  sleeper e2e-cd
  d network connect e2e-n4 e2e-cd
  has "$(insp e2e-cd '{{range $k,$v := .NetworkSettings.Networks}}{{$k}} {{end}}')" e2e-n4
  has "$(d exec e2e-cd ls /sys/class/net)" eth1
  d network disconnect e2e-n4 e2e-cd
  lacks "$(insp e2e-cd '{{range $k,$v := .NetworkSettings.Networks}}{{$k}} {{end}}')" e2e-n4
}
t_network_static_ip_is_assigned_to_the_container() {
  d network create e2e-n5 --subnet 172.31.20.0/24 >/dev/null
  sleeper e2e-ip --network e2e-n5 --ip 172.31.20.10
  eq "$(insp e2e-ip '{{(index .NetworkSettings.Networks "e2e-n5").IPAddress}}')" 172.31.20.10
  has "$(d exec e2e-ip ip -4 addr show eth0)" 172.31.20.10
}
t_network_mac_address_flag_is_applied() {
  sleeper e2e-mac --mac-address 02:42:ac:11:00:99
  eq "$(d exec e2e-mac cat /sys/class/net/eth0/address)" 02:42:ac:11:00:99
  eq "$(insp e2e-mac '{{.NetworkSettings.MacAddress}}')" 02:42:ac:11:00:99
}
t_network_mode_none_has_no_external_interface() {
  eq "$(d run --rm --network none "$IMG" ls /sys/class/net)" lo
}
# The namespace comes ready from create on a first start and from clone3 on a restart. Both must look the same inside.
t_network_mode_none_looks_the_same_after_a_restart() {
  local probe first again
  probe='cat /sys/class/net/lo/flags /proc/sys/net/ipv4/ip_unprivileged_port_start /proc/sys/net/ipv4/ping_group_range; ls /sys/class/net; ping -c1 -W1 127.0.0.1 >/dev/null && echo loopback-ok'
  first=$(d run --name e2e-none-again --network none "$IMG" sh -c "$probe")
  has "$first" loopback-ok
  d start e2e-none-again >/dev/null
  d wait e2e-none-again >/dev/null
  again=$(d logs e2e-none-again)
  eq "$again" "$first
$first"
}
t_network_mode_none_containers_have_separate_namespaces() {
  local a b host
  d run -d --name e2e-none-a --network none "$IMG" sleep 600 >/dev/null
  d run -d --name e2e-none-b --network none "$IMG" sleep 600 >/dev/null
  a=$(d exec e2e-none-a readlink /proc/self/ns/net)
  b=$(d exec e2e-none-b readlink /proc/self/ns/net)
  host=$(d run --rm --network host "$IMG" readlink /proc/self/ns/net)
  nonempty "$a" && nonempty "$b"
  [ "$a" != "$b" ] || { echo "two --network none containers share $a"; return 1; }
  [ "$a" != "$host" ] && [ "$b" != "$host" ] || { echo "a --network none container is in the VM namespace $host"; return 1; }
}
t_network_mode_host_shares_the_vm_network() {
  exit_is 0 d run --rm --network host "$IMG" test -e /sys/class/net/eth0
}
t_network_mode_container_shares_another_containers_network() {
  sleeper e2e-nc1
  eq "$(d run --rm --network container:e2e-nc1 "$IMG" cat /sys/class/net/eth0/address)" \
     "$(d exec e2e-nc1 cat /sys/class/net/eth0/address)"
}
t_network_internal_network_blocks_outbound_traffic() {
  d network create --internal e2e-n6 >/dev/null
  serve e2e-internal-web --network e2e-n6 --network-alias internal-api
  sleeper e2e-internal-client --network e2e-n6 --cap-add NET_ADMIN
  wait_for 20 d exec e2e-internal-client wget -qO- http://e2e-internal-web
  eq "$(d exec e2e-internal-client wget -qO- http://e2e-internal-web)" hi
  local gw target ordinary_gw answer
  gw=$(insp e2e-internal-client '{{.NetworkSettings.Gateway}}')
  ordinary_gw=$(d network inspect -f '{{(index .IPAM.Config 0).Gateway}}' bridge)
  target=$(insp e2e-internal-web '{{.NetworkSettings.IPAddress}}')
  answer=$(d exec e2e-internal-client nslookup internal-api "$gw")
  has "$answer" "$target"
  # Control over the real internet: one slow answer must not fail the check.
  answer=""; for _ in 1 2 3; do answer=$(d run --rm "$IMG" nslookup -timeout=5 example.com "$ordinary_gw") && break; done
  has "$answer" example.com
  fails d exec e2e-internal-client nslookup example.com "$gw"
  d exec e2e-internal-client ip route replace default via "$gw"
  fails d exec e2e-internal-client nslookup -timeout=2 example.com "$ordinary_gw"
  fails d exec e2e-internal-client wget -q -T 5 -O /dev/null http://1.1.1.1
  fails d run --rm "$IMG" wget -q -T 5 -O /dev/null "http://$target"
}
t_network_internal_network_never_takes_the_default_route() {
  d network create --internal e2e-n12 >/dev/null
  local gw; gw=$(d network inspect -f '{{(index .IPAM.Config 0).Gateway}}' bridge)
  # Connected before start: the internal network is the container's own, so it takes eth0.
  d create --name e2e-route-before --network e2e-n12 "$IMG" sleep 600 >/dev/null
  d network connect bridge e2e-route-before
  d start e2e-route-before >/dev/null
  has "$(d exec e2e-route-before ip route)" "default via $gw "
  # Started on the internal network only, then connected to bridge.
  sleeper e2e-route-after --network e2e-n12
  lacks "$(d exec e2e-route-after ip route)" default
  d network connect bridge e2e-route-after
  has "$(d exec e2e-route-after ip route)" "default via $gw "
}
t_network_default_route_moves_when_a_network_is_disconnected() {
  d network create --ipv6 --subnet fd77:d1::/64 e2e-n13 >/dev/null
  d network create --ipv6 --subnet fd77:d2::/64 e2e-n14 >/dev/null
  d network create --internal e2e-n15 >/dev/null
  local gw; gw=$(d network inspect -f '{{(index .IPAM.Config 0).Gateway}}' e2e-n14)
  sleeper e2e-route-move --network e2e-n13
  d network connect e2e-n15 e2e-route-move
  d network connect e2e-n14 e2e-route-move
  d network disconnect e2e-n13 e2e-route-move
  has "$(d exec e2e-route-move ip route)" "default via $gw "
  has "$(d exec e2e-route-move ip -6 route)" "default via fd77:d2::1 "
  # Only the internal network is left: no default route.
  d network disconnect e2e-n14 e2e-route-move
  lacks "$(d exec e2e-route-move ip route)" default
  lacks "$(d exec e2e-route-move ip -6 route)" default
}
t_dns_dns_flags_and_add_host_write_resolv_conf_and_hosts() {
  local r; r=$(d run --rm --dns 9.9.9.9 --dns-search example.test --dns-option ndots:2 --add-host foo.test:1.2.3.4 \
    "$IMG" sh -c 'cat /etc/resolv.conf /etc/hosts')
  has "$r" "nameserver 9.9.9.9"; has "$r" "example.test"; has "$r" "ndots:2"; has "$r" "1.2.3.4"
}
t_port_publish_tcp_reaches_the_container() {
  local p; p=$(port 10)
  serve e2e-p1 -p "$p:80"
  wait_for 20 http_get "http://127.0.0.1:$p/"
  eq "$(http_get "http://127.0.0.1:$p/")" hi
  has "$(d port e2e-p1 80/tcp)" ":$p"
}
t_port_publish_bound_to_loopback_only_is_reachable_on_loopback() {
  local p; p=$(port 11)
  serve e2e-p2 -p "127.0.0.1:$p:80"
  wait_for 20 http_get "http://127.0.0.1:$p/"
  eq "$(http_get "http://127.0.0.1:$p/")" hi
}
t_port_publish_all_picks_random_host_ports() {
  serve e2e-p3 --expose 80 -P
  local hp; hp=$(d port e2e-p3 80/tcp | head -1 | sed 's/.*://')
  nonempty "$hp" random-port
  wait_for 20 http_get "http://127.0.0.1:$hp/"
  eq "$(http_get "http://127.0.0.1:$hp/")" hi
}
t_port_publish_udp_datagrams_reach_the_container() {
  local p; p=$(port 12)
  d run -d --name e2e-p4 -p "$p:5000/udp" "$IMG" sh -c 'nc -u -l -p 5000 | head -n 1' >/dev/null
  sleep 2

  for _ in 1 2 3 4 5; do
    printf 'ping-udp\n' | nc -u -w1 127.0.0.1 "$p" || true
    case $(d logs e2e-p4 2>&1) in *ping-udp*) return 0 ;; esac
    sleep 1
  done
  echo "datagram never arrived; logs: $(d logs e2e-p4 2>&1)"; return 1
}
t_port_publish_conflict_with_a_used_port_is_rejected() {
  local p; p=$(port 13)
  serve e2e-p5 -p "$p:80"
  fails d run -d --name e2e-p6 -p "$p:80" "$IMG" sleep 5
}
t_port_publish_is_released_when_the_container_stops() {
  local p; p=$(port 14)
  serve e2e-p7 -p "$p:80"
  wait_for 20 http_get "http://127.0.0.1:$p/"
  d rm -f e2e-p7 >/dev/null
  sleep 1
  fails curl -sf --max-time 3 "http://127.0.0.1:$p/"
  serve e2e-p8 -p "$p:80"
}

# Back-to-back new connections: closing one must not touch the next one, which can get the same descriptor number.
t_port_publish_connection_burst_drops_nothing() {
  local p; p=$(port 15)
  serve e2e-p9 -p "127.0.0.1:$p:80"
  wait_for 20 http_get "http://127.0.0.1:$p/"
  python3 -I - "$p" <<'PY'
import http.client, sys
port, failed = int(sys.argv[1]), 0
for _ in range(1000):
    try:
        connection = http.client.HTTPConnection("127.0.0.1", port, timeout=5)
        connection.request("GET", "/")
        response = connection.getresponse()
        response.read()
        connection.close()
        failed += response.status != 200
    except (OSError, http.client.HTTPException):
        failed += 1
sys.exit(f"{failed} of 1000 connections failed" if failed else 0)
PY
}

t_network_ls_filters_by_label_name_and_driver() {
  d network create --label e2e.team=a e2e-fn-a >/dev/null
  d network create e2e-fn-b >/dev/null
  d network create e2e-fn-ab >/dev/null
  eq "$(d network ls --filter label=e2e.team=a --format '{{.Name}}')" e2e-fn-a
  eq "$(d network ls --filter label=e2e.team --format '{{.Name}}')" e2e-fn-a
  eq "$(d network ls --filter name=e2e-fn-a --format '{{.Name}}' | names_of)" "e2e-fn-a e2e-fn-ab "
  eq "$(d network ls --filter 'name=^e2e-fn-a$' --format '{{.Name}}')" e2e-fn-a
  eq "$(d network ls --filter driver=bridge --filter name=e2e-fn- --format '{{.Name}}' | names_of)" "e2e-fn-a e2e-fn-ab e2e-fn-b "
  eq "$(d network ls --filter driver=overlay --filter name=e2e-fn- -q | count)" 0
  eq "$(d network ls --filter type=custom --filter name=e2e-fn- -q | count)" 3
  local builtin; builtin=$(d network ls --filter type=builtin --format '{{.Name}}' | names_of)
  has "$builtin" "bridge "; has "$builtin" "host "; has "$builtin" "none "
  lacks "$builtin" e2e-fn-
  local id; id=$(d network inspect -f '{{.Id}}' e2e-fn-b)
  eq "$(d network ls --filter "id=${id:0:12}" --format '{{.Name}}')" e2e-fn-b
  eq "$(d network ls --no-trunc -q --filter 'name=^e2e-fn-b$')" "$id"
  fails d network ls --filter bogus=1
}

t_network_disconnect_none_leaves_the_container_running_with_no_network() {
  sleeper e2e-dn --network none
  has "$(insp e2e-dn '{{json .NetworkSettings.Networks}}')" '"none"'
  d network disconnect none e2e-dn >/dev/null
  eq "$(insp e2e-dn '{{len .NetworkSettings.Networks}}')" 0
  is_running e2e-dn
  fails d network disconnect none e2e-dn
  fails d network disconnect none e2e-no-such-container
}

t_network_a_container_that_left_none_keeps_the_network_it_joined() {
  d network create e2e-ln >/dev/null
  sleeper e2e-lnb --network e2e-ln
  sleeper e2e-lna --network none
  has "$(d network connect e2e-ln e2e-lna 2>&1)" "private (none) mode"
  d network disconnect none e2e-lna >/dev/null
  d network connect e2e-ln e2e-lna
  local round; for round in "" restart; do
    [ -z "$round" ] || d "$round" -t 0 e2e-lna >/dev/null
    has "$(d exec e2e-lna ip -4 addr show eth0)" "$(ip_on e2e-lna e2e-ln)/"
    has "$(d exec e2e-lna ip route)" "default via"
    d exec e2e-lna ping -c1 -W3 e2e-lnb >/dev/null
  done
  d network disconnect e2e-ln e2e-lna; d restart -t 0 e2e-lna >/dev/null
  eq "$(d exec e2e-lna ls /sys/class/net)" lo
}

t_network_a_container_in_a_shared_namespace_joins_no_other() {
  d network create e2e-sh >/dev/null
  sleeper e2e-sho; sleeper e2e-shj --network container:e2e-sho; sleeper e2e-shh --network host
  local round c; for round in running stopped; do
    for c in e2e-shj e2e-shh; do has "$(d network connect e2e-sh "$c" 2>&1)" "sharing network namespace"; done
    d stop -t 0 e2e-shj e2e-shh >/dev/null
  done
  has "$(d network connect host e2e-sho 2>&1)" "must be created in host network mode"
  has "$(d network connect none e2e-sho 2>&1)" "private (none) mode"
}

t_network_removing_a_stopped_container_keeps_the_names_of_the_one_with_its_address() {
  d network create e2e-ra --subnet 10.77.41.0/24 >/dev/null
  sleeper e2e-rask --network e2e-ra
  sleeper e2e-raold --network e2e-ra --ip 10.77.41.9; d stop -t 0 e2e-raold >/dev/null
  sleeper e2e-ranew --network e2e-ra --ip 10.77.41.9 --network-alias web
  d rm e2e-raold >/dev/null
  local name; for name in e2e-ranew web; do has "$(d exec e2e-rask nslookup "$name")" 10.77.41.9; done
  fails d exec e2e-rask ping -c1 -W1 e2e-raold
}

t_network_connected_between_two_automatic_restarts_is_there_after_the_next() {
  d network create e2e-br >/dev/null
  # Fails until it has a second network: each wait is longer, so there is time to connect one.
  d run -d --name e2e-brc --restart always "$IMG" sh -c 'ls /sys/class/net | grep -q eth1 || exit 1; exec sleep 600' >/dev/null
  local i; for i in $(seq 100); do
    [ "$(insp e2e-brc '{{.State.Status}} {{ge .RestartCount 5}}')" = "restarting true" ] && break; sleep 0.1
  done
  eq "$(insp e2e-brc '{{.State.Status}}')" restarting
  d network connect e2e-br e2e-brc
  for i in $(seq 150); do is_running e2e-brc && d exec e2e-brc ip -4 addr show eth1 >/dev/null 2>&1 && break; sleep 0.1; done
  has "$(d exec e2e-brc ip -4 addr show eth1)" "$(ip_on e2e-brc e2e-br)/"
}
