-- Pi-hole wants a login first, and only has room for a few at a time. So this
-- also logs out.
local headers = {}

if settings.password ~= "" then
  local login = http.post("/api/auth", { json = { password = settings.password } })

  if login.status == 401 then error("Pi-hole didn't accept the password") end
  if login.status == 429 then error("Pi-hole has too many logins right now") end
  if login.status ~= 200 or not login.json then error("This isn't a Pi-hole of version 6 or later") end

  -- There is none when Pi-hole has no password
  headers["X-FTL-SID"] = login.json.session.sid
end

local stats = http.get("/api/stats/summary", { headers = headers })

if headers["X-FTL-SID"] then
  http.delete("/api/auth", { headers = headers })
end

if stats.status == 401 then error("Pi-hole needs a password") end
if stats.status ~= 200 or not stats.json then error("This isn't a Pi-hole of version 6 or later") end

return stats.json
