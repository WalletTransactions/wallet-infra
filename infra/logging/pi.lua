-- Запись журнала Pi → те же поля, что у контейнеров: container_name, env, message.
-- Время — момент записи в журнал; у JSON-логов его потом уточняет ts (parsers.conf).
function pi_record(tag, ts, r)
    local us = tonumber(r["__REALTIME_TIMESTAMP"])
    local unit = r["UNIT"] or r["_SYSTEMD_UNIT"]
    local msg = r["MESSAGE"]
    if not us or not unit or type(msg) ~= "string" then return -1, 0, 0 end
    return 1, us / 1000000, {
        container_name = (unit:gsub("%.service$", "")), env = "prod", host = "pi", message = msg,
    }
end
