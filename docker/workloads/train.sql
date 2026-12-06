PRAGMA temp_store=MEMORY;
CREATE TABLE orders(id INTEGER PRIMARY KEY, customer INTEGER, amount INTEGER, category TEXT);
BEGIN;
WITH RECURSIVE seq(x) AS (VALUES(1) UNION ALL SELECT x+1 FROM seq WHERE x<20000)
INSERT INTO orders SELECT x, (x*17)%1000, (x*7919)%100000, printf('cat%d',x%13) FROM seq;
COMMIT;
CREATE INDEX idx_customer ON orders(customer);
CREATE INDEX idx_category ON orders(category);
SELECT count(*),sum(amount),min(amount),max(amount) FROM orders;
SELECT category,count(*),sum(amount) FROM orders GROUP BY category ORDER BY category;
SELECT customer,sum(amount) AS total FROM orders GROUP BY customer ORDER BY total DESC,customer LIMIT 20;
SELECT sum(a.amount+b.amount) FROM orders a JOIN orders b ON a.id=b.id+1 WHERE a.customer<50;
BEGIN;
UPDATE orders SET amount=amount+7 WHERE customer BETWEEN 50 AND 150;
DELETE FROM orders WHERE id%19=0;
COMMIT;
SELECT count(*),sum(amount) FROM orders;
PRAGMA integrity_check;
