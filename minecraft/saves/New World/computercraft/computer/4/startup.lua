-- startup.lua (общий для обоих ПК, если ID одинаковый)
-- Определяем сторону рычага: например, "left" для одного, "right" для другого.
-- Поскольку ФС общая, сторона задаётся в переменной ниже вручную для каждого ПК,
-- либо определяется по активному сигналу.
local wasOn = false

-- Бесконечный цикл: компьютер не выйдет в консоль
while true do
    os.pullEvent("redstone")
    if rs.getInput("left") then
        shell.run("preprocessor.lua")
    elseif rs.getInput("right") then
        shell.run("plot_results.lua")
    end
end