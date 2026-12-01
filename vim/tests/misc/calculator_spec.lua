local root = vim.fn.fnamemodify(debug.getinfo(1, 'S').source:sub(2), ':p:h:h:h')
vim.opt.runtimepath:prepend(root)

local calculate = require('lu5je0.misc.calculator').calculate

local cases = {
  { '1 + 1', 2, '基础加法' },
  { '5 - 2', 3, '基础减法' },
  { '3 * 4', 12, '基础乘法' },
  { '10 / 2', 5, '基础除法' },
  { '2 ^ 3', 8, '幂运算' },
  { '2 + 3 * 4', 14, '运算符优先级' },
  { '(2 + 3) * 4', 20, '括号改变优先级' },
  { '((2 + 3) * 4) + 1', 21, '嵌套括号' },
  { '3 + -2', 1, '负数运算' },
  { '-2 + 3', 1, '负数运算' },
  { '3 + 5 * (2 - 8)^2 / 4', 48, '复杂表达式' },
  { '  2 +  3 * 4   ', 14, '带空格的表达式' },
  { '42', 42, '边界情况：单一数字' },
}

for _, case in ipairs(cases) do
  local expression, expected, name = unpack(case)
  local actual = calculate(expression)
  assert(actual == expected, ('%s (%s): expected %s, got %s'):format(name, expression, expected, tostring(actual)))
  print(('PASS %s (%s)'):format(name, expression))
end
