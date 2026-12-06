import random, string

def fib(n):
    return n if n < 2 else fib(n-1) + fib(n-2)

def work(n):
    d = {}
    for i in range(n):
        d[i % 997] = d.get(i % 997, 0) + i
    s = "".join(string.ascii_letters[i % 52] for i in range(n % 5000))
    xs = [random.random() for _ in range(2000)]
    xs.sort()
    return sum(d.values()) + len(s) + int(xs[0] * 10)

total = 0
for _ in range(400):
    total += fib(20) + work(60000)
print(total % 1000003)
