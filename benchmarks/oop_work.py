class Base:
    def __init__(self, v: int):
        self.v = v
    def compute(self) -> int:
        return self.v * 2

class Child(Base):
    def compute(self) -> int:
        return super().compute() + 1

total = 0
i = 0
while i < 20000:
    c = Child(i)
    total = total + c.compute()
    i = i + 1
print(total)
