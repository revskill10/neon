#!/bin/bash
# ParadeDB's own SQL regression suite (pg_search/tests/pg_regress at hb/pg19, exported with LF endings to D:\tmp\pdbsrc)
# against Postgres 19 from our compute image, psql as pgrx's runner calls it: echo all, quiet, terse; setup first, then
# every test in order in one database. Compared on the host with blank lines ignored.
I=${1:?the compute image, e.g. compute-neon-v19:810f8bc54}; N=pg19-paradedb; R=${2:?the exported pg_regress directory (git -c core.autocrlf=false archive hb/pg19 pg_search/tests/pg_regress)}; O=${3:-D:/tmp/paradedb19}
rm -rf $O; mkdir -p $O/results
docker rm -f $N >/dev/null 2>&1
docker run -d --name $N --entrypoint sh $I -c 'mkdir -p /tmp/pg; initdb -D /tmp/pg/data -U postgres --auth=trust --locale=C --encoding=UTF8 >/tmp/pg/init.log 2>&1 && exec postgres -D /tmp/pg/data -c shared_preload_libraries=pg_search -c listen_addresses=localhost -c max_connections=200' >/dev/null
for i in $(seq 1 60); do docker exec $N pg_isready -h localhost -U postgres >/dev/null 2>&1 && break; sleep 2; done
docker exec $N createdb -h localhost -U postgres regression
MSYS_NO_PATHCONV=1 docker exec $N mkdir -p /tmp/rg
MSYS_NO_PATHCONV=1 docker cp "$R/sql" $N:/tmp/rg/sql; MSYS_NO_PATHCONV=1 docker cp "$R/common" $N:/tmp/rg/common
for t in setup $(ls $R/sql | sed 's/\.sql$//' | grep -v '^setup$'); do
  MSYS_NO_PATHCONV=1 docker exec -w /tmp/rg -e "PGOPTIONS=-c client_min_messages=warning" -e PGTZ=PST8PDT -e "PGDATESTYLE=Postgres, MDY" -e LC_MESSAGES=C $N sh -c "psql -X -a -q -v VERBOSITY=terse -h localhost -U postgres -d regression < sql/$t.sql 2>&1" > $O/results/$t.out 2>&1
done
docker rm -f $N >/dev/null
pass=0; fail=0; : > $O/fails.txt
for r in $O/results/*.out; do t=$(basename $r .out); if diff -q -w -B "$R/expected/$t.out" "$r" >/dev/null 2>&1; then pass=$((pass+1)); else fail=$((fail+1)); echo $t >> $O/fails.txt; fi; done
echo "pass=$pass fail=$fail" > $O/summary.txt
