-- monitor_info.lua — выводит список всех мониторов и их параметры
term.clear()
term.setCursorPos(1, 1)
term.setTextColor(colors.yellow)
term.write("Monitors found:")
print()

local found = 0
for _, name in ipairs(peripheral.getNames()) do
    if peripheral.getType(name) == "monitor" then
        found = found + 1
        local mon = peripheral.wrap(name)
        mon.setTextScale(0.5)
        local w, h = mon.getSize()
        local isAdv = mon.isColor and mon.isColor() and "Advanced" or "Normal"

        term.setTextColor(colors.white)
        term.write(string.format("%d) name: %-12s size: %dx%d  type: %s\n",
            found, name, w, h, isAdv))

        -- Покажем на самом мониторе, что это за монитор
        mon.setBackgroundColor(colors.black)
        mon.clear()
        mon.setCursorPos(1, 1)
        mon.setTextColor(colors.lime)
        mon.write("This is: " .. name)
        mon.setCursorPos(1, 2)
        mon.write(string.format("Size: %dx%d", w, h))
        mon.setCursorPos(1, 3)
        mon.write(isAdv)
    end
end

if found == 0 then
    term.setTextColor(colors.red)
    print("No monitors found.")
else
    term.setTextColor(colors.lightGray)
    print("\nEach monitor now shows its own name.")
end