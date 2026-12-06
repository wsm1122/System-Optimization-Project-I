local n = tonumber(arg[1]) or 20000
local seed = tonumber(arg[2]) or 42
local rows = {}
for i=1,n do
  seed = (seed * 1103515245 + 12345) % 2147483648
  rows[i] = {key=seed, text=string.format("record:%08d:%03d",seed,i%97)}
end
table.sort(rows,function(a,b) return a.key<b.key end)
local sum=0
local counts={}
for i,row in ipairs(rows) do
  local k=tonumber(string.match(row.text,":(%d+)$"))
  counts[k]=(counts[k] or 0)+1
  sum=(sum+row.key+i*k)%1000000007
end
local function fib(n) if n<2 then return n end return fib(n-1)+fib(n-2) end
print(string.format("%d %d %d",#rows,sum,fib(24)))
