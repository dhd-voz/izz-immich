# shellcheck shell=bash
# The exported report may be posted publicly: secrets must go, support facts stay.
echo "== report redaction (04)"
fresh; cat > "$TT/leak" <<'IN'
db url postgres://immich:s3cr3tA@database:5432/immich
db url postgresql://immich:sl/ash@B@database/immich
redis://:s3cr3tC@redis:6379
clone https://ghp_s3cr3tD@github.com/x/y
DB_PASSWORD="s3cr3tE long passE"
  - POSTGRES_PASSWORD='s3cr3tF long passF'
export DB_PASSWORD=s3cr3tG long passG
immich_server  | DB_PASSWORD=s3cr3tH long passH
DB_PASSWORD="s3cr3tI never closed passI
DB_PASSWORD="s3cr3tJ \" quoted passJ"
Authorization: Basic s3cr3tK=
curl -H "Authorization: Basic s3cr3tL==" http://127.0.0.1:2283
{"authorization":"Basic s3cr3tM==","ok":true}
opts { 'password': 's3cr3tN n2N', 'host': 'database' }
opts { password: 's3cr3tO n2O', apiKey: "s3cr3tP n2P", host: 'database' }
{"apiKey":"s3cr3tQ\"tailQ","host":"database"}
json in json {\"password\":\"s3cr3tR n2R\",\"host\":\"database\"}
GET https://photos.example.org/share/s3cr3tS-_abc/photos/1
GET /api/shared-links/me?key=s3cr3tT&slug=s3cr3tU
GET /s/s3cr3tV
Cookie: immich_access_token=s3cr3tW; immich_auth_type=password; other=s3cr3tX
x-immich-share-key: s3cr3tY
psql --password s3cr3tZ -h database
IN
printf 'bad byte DB_PASSWORD=x\377s3cr3t0 pass0\n' >> "$TT/leak"
cat > "$TT/ips" <<'IN'
[2001:db8::1]:443 and 2001:db8:0:1:2:3:4:5
2001:db8::1:2:3:4 2001:db8:77::
fe80::aa:bb%eth0 ::ffff:c0a8:0105 64:ff9b::203.0.113.7 ::ffff:203.0.113.8
100.101.2.4 and 100.1.2.3
IN
o=$(run "redact_report < '$TT/leak'")
hasnt "no secret of any form is left" "s3cr3t" "$o"
for x in long pass n2 tailQ sl/ash 'ash@B'; do hasnt "no tail of a secret is left ($x)" "$x" "$(sed -E 's/(PASSWORD|[Pp]assword)//g' <<< "$o")"; done
[ "$(wc -l <<< "$o")" = "$(wc -l < "$TT/leak")" ] && ok "every line of the input is still there" || bad "lines lost" "$o"
has "the database host stays" "@database:5432/immich" "$o"; has "fields after a quoted secret stay" "'host': 'database'" "$o"
o=$(run "redact_report < '$TT/ips'")
for x in 2001 db8 fe80 c0a8 64:ff9b 203.0 100.101 100.1.2.3; do hasnt "address hidden: $x" "$x" "$o"; done
# What support needs. The input must come out byte for byte.
cat > "$TT/keep" <<'IN'
listen 127.0.0.1:2283 127.0.0.1 127.0.0.1 0.0.0.0:22 0.0.0.0 0.0.0.0
LISTEN 0 511 [::]:2283 [::]:* and [::1]:5432 [::1]:*
tcp6 :::80 :::* ::1 ::1:5432 ::ffff:127.0.0.1
image v3.4.3 server 3.4.3 time 12:34:56 2026-12-23T12:34:56.789Z
immich-cli@sha256:893e12b5de29e0a75212b8383632bb102b919f30fd93e09b776ce77f1f18565e
sha256:c3e5f0bf6061a3a2e7d7ac06abc80665707d2f4c91e90d76f22e4168863fb472
file /usr/share/keyrings/docker.gpg /usr/local/share/man
url http://127.0.0.1:2283/api/server/ping
db=ok result=ok uuid ok port=2283
IN
o=$(run "redact_report < '$TT/keep'")
[ "$o" = "$(cat "$TT/keep")" ] && ok "facts needed for support are untouched" || bad "over-redaction" "$(diff <(cat "$TT/keep") <(echo "$o"))"
