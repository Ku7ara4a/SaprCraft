local SIDE = "top"
local wasOn = false

while true do
    os.pullEvent("redstone")
    local isOn = rs.getInput(SIDE)
    if isOn and not wasOn then
        commands.exec("weather clear")
        commands.exec("time set day")
    end
    wasOn = isOn
end