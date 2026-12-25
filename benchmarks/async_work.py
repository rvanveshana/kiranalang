import asyncio

async def work(n: int) -> int:
    return n * 3 + 1

async def main():
    total = 0
    for i in range(200):
        t1 = asyncio.create_task(work(i))
        t2 = asyncio.create_task(work(i + 1))
        total += await t1 + await t2
    print(total)

asyncio.run(main())
