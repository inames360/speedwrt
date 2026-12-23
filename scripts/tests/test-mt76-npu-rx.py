#!/usr/bin/env python3
"""Exercise the actual patched NPU RX function with host ownership stubs.

Usage: python3 scripts/tests/test-mt76-npu-rx.py /path/to/patched/mt76
Run package/kernel/mt76/prepare first. Requires a host C compiler.
This checks software queue/page ownership, not DMA ordering on real hardware.
"""
import pathlib
import subprocess
import sys
import tempfile


STUBS = r'''
#include <assert.h>
#include <errno.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

typedef uint32_t u32;
#define SLOTS 32
#define BUF_LEN 1800
#define NPU_RX_DMA_DESC_DONE_MASK (1U << 31)
#define NPU_RX_DMA_DESC_CUR_LEN_MASK 0xffffU
#define NPU_RX_DMA_PKT_COUNT_MASK 0xffU
#define FIELD_GET(mask, value) (((value) & (mask)) >> __builtin_ctz(mask))
#define READ_ONCE(value) (value)
#define unlikely(value) (value)
#define max_t(type, a, b) ((type)(a) > (type)(b) ? (type)(a) : (type)(b))

struct page { char data[2048]; unsigned int synced, returned, delivered; };
struct skb_shared_info { int nr_frags; struct page *frags[MAX_SKB_FRAGS]; };
struct sk_buff { struct page *head; int len; bool live, recycle; struct skb_shared_info sh; };
struct airoha_npu_rx_dma_desc { u32 ctrl, info; };
struct mt76_queue_entry { char *buf; uintptr_t dma_addr[1]; int dma_len[1]; };
struct mt76_queue {
    struct airoha_npu_rx_dma_desc *desc;
    struct mt76_queue_entry *entry;
    int tail, queued, ndesc, buf_size, pending;
    struct sk_buff *rx_head;
    void *page_pool;
};
enum mt76_rxq_id { MT_RXQ_MAIN, MT_RXQ_NPU0, MT_RXQ_COUNT };
struct mt76_dev;
struct net_device { struct mt76_dev *priv; };
struct napi_struct { struct net_device *dev; };
struct mt76_driver_ops {
    void (*rx_skb)(struct mt76_dev *, enum mt76_rxq_id, struct sk_buff *, u32 *);
};
struct mt76_dev {
    void *dma_dev;
    const struct mt76_driver_ops *drv;
    struct napi_struct napi[MT_RXQ_COUNT];
    struct mt76_queue q_rx[MT_RXQ_COUNT];
};
static struct page pages[SLOTS];
static struct airoha_npu_rx_dma_desc descriptors[SLOTS];
static struct mt76_queue_entry entries[SLOTS];
static struct sk_buff packet;
static int synced, barriers, delivered, completed, last_len, last_frags;
static u32 last_info;
static bool fail_alloc;

static struct mt76_dev *mt76_priv(struct net_device *dev) { return dev->priv; }
static void dma_rmb(void) { barriers++; }
static int page_pool_get_dma_dir(void *pool) { (void)pool; return 0; }
static void dma_sync_single_for_cpu(void *dev, uintptr_t addr, int len, int dir)
{
    (void)dev; (void)dir;
    assert(len == BUF_LEN);
    assert(((struct page *)addr)->synced++ == 0);
    synced++;
}
static struct page *virt_to_head_page(void *buf) { return (struct page *)buf; }
static char *page_address(struct page *page) { return page->data; }
static void put_page(struct page *page)
{
    assert(page >= pages && page < pages + SLOTS);
    assert(page->synced && !page->delivered && page->returned++ == 0);
}
static void mt76_put_page_pool_buf(void *buf, bool direct)
{ (void)direct; put_page(buf); }
static void dev_kfree_skb(struct sk_buff *skb)
{
    if (!skb) return;
    assert(skb == &packet && skb->live);
    skb->live = false;
    if (skb->recycle) put_page(skb->head);
    for (int i = 0; i < skb->sh.nr_frags; i++) put_page(skb->sh.frags[i]);
}
static struct sk_buff *napi_build_skb(void *buf, int size)
{
    assert(size == 2048 && !packet.live);
    if (fail_alloc) return NULL;
    memset(&packet, 0, sizeof(packet));
    packet.head = buf;
    packet.live = true;
    return &packet;
}
static void __skb_put(struct sk_buff *skb, int len) { skb->len += len; }
static void skb_reset_mac_header(struct sk_buff *skb) { (void)skb; }
static void skb_mark_for_recycle(struct sk_buff *skb) { skb->recycle = true; }
static struct skb_shared_info *skb_shinfo(struct sk_buff *skb) { return &skb->sh; }
static void skb_add_rx_frag(struct sk_buff *skb, int n, struct page *page,
                           long offset, int len, int size)
{
    assert(skb->live && n == skb->sh.nr_frags && n < MAX_SKB_FRAGS);
    assert(offset == 0 && size == 2048);
    skb->sh.frags[n] = page;
    skb->sh.nr_frags++;
    skb->len += len;
}
static void rx_skb(struct mt76_dev *dev, enum mt76_rxq_id qid,
                   struct sk_buff *skb, u32 *info)
{
    (void)dev;
    assert(qid == MT_RXQ_NPU0 && skb->live && skb->recycle);
    skb->live = false;
    skb->head->delivered++;
    for (int i = 0; i < skb->sh.nr_frags; i++) {
        /* fragments stay in ring order */
        assert(skb->sh.frags[i] == &pages[(skb->head - pages + i + 1) % SLOTS]);
        skb->sh.frags[i]->delivered++;
    }
    last_len = skb->len;
    last_frags = skb->sh.nr_frags;
    last_info = *info;
    delivered++;
}
static void mt76_rx_poll_complete(struct mt76_dev *dev, enum mt76_rxq_id qid,
                                  struct napi_struct *napi)
{ assert(napi == &dev->napi[qid]); completed++; }
static const struct mt76_driver_ops ops = { .rx_skb = rx_skb };
'''

CASES = r'''
static struct mt76_dev dev;
static struct net_device netdev = { &dev };

static struct mt76_queue *setup(int tail, int count)
{
    memset(pages, 0, sizeof(pages));
    memset(&packet, 0, sizeof(packet));
    memset(&dev, 0, sizeof(dev));
    synced = barriers = delivered = completed = last_len = last_frags = 0;
    fail_alloc = false;
    for (int i = 0; i < SLOTS; i++) {
        entries[i] = (struct mt76_queue_entry){
            .buf = pages[i].data, .dma_addr = { (uintptr_t)&pages[i] },
            .dma_len = { BUF_LEN }
        };
        descriptors[i] = (struct airoha_npu_rx_dma_desc){
            .ctrl = NPU_RX_DMA_DESC_DONE_MASK | 64, .info = 0x1000U + i * 256
        };
    }
    descriptors[tail].info |= count;
    dev.drv = &ops;
    dev.napi[MT_RXQ_NPU0].dev = &netdev;
    dev.q_rx[MT_RXQ_NPU0] = (struct mt76_queue){
        .desc = descriptors, .entry = entries, .tail = tail,
        .queued = SLOTS - 1, .ndesc = SLOTS, .buf_size = 2048
    };
    return &dev.q_rx[MT_RXQ_NPU0];
}

static int poll(void) { return mt76_npu_rx_process_entry(&dev.napi[MT_RXQ_NPU0]); }

/* each consumed slot has given up its page, to the stack or to the pool */
static void check_consumed(struct mt76_queue *q, int tail, int consumed, bool deliver)
{
    assert(q->tail == (tail + consumed) % SLOTS);
    assert(q->queued == SLOTS - 1 - consumed);
    assert(synced == consumed && !q->rx_head && !q->pending && !packet.live);
    assert(delivered == deliver && completed == deliver);
    for (int i = 0; i < SLOTS; i++) {
        struct page *page = &pages[(tail + i) % SLOTS];
        char *buf = entries[(tail + i) % SLOTS].buf;
        if (i < consumed) {
            assert(!buf && page->delivered == deliver && page->returned == !deliver);
        } else {
            assert(buf == page->data && !page->delivered && !page->returned);
        }
    }
}

int main(void)
{
    unsigned int cases = 0;
    for (int tail = 0; tail < SLOTS; tail++) {
        for (int count = 0; count < SLOTS; count++) {
            int frames = count ? count : 1;
            bool fits = frames <= MAX_SKB_FRAGS + 1;
            u32 info = 0x1000U + (tail + frames - 1) % SLOTS * 256 + (frames == 1 ? count : 0);

            for (int oom = 0; oom < 2; oom++, cases++) {
                struct mt76_queue *q = setup(tail, count);
                fail_alloc = oom;
                assert(!poll());
                check_consumed(q, tail, frames, fits && !oom);
                if (delivered)
                    assert(last_len == frames * 64 && last_frags == frames - 1 &&
                           last_info == info);
            }
            /* the NPU has written only the first descriptors of the packet */
            for (int split = 1; split < frames; split++) {
                for (int mode = 0; mode < 2; mode++, cases++) {
                    struct mt76_queue *q = setup(tail, count);
                    int hold = (tail + split) % SLOTS;
                    if (mode) q->queued = split;
                    else descriptors[hold].ctrl = 64;
                    assert(poll() == -EBUSY && poll() == -EBUSY);
                    assert(!delivered && q->pending == frames - split);
                    assert(q->tail == hold && synced == split);
                    if (mode) q->queued = SLOTS - 1 - split;
                    else descriptors[hold].ctrl |= NPU_RX_DMA_DESC_DONE_MASK;
                    assert(!poll());
                    check_consumed(q, tail, frames, fits);
                    if (fits)
                        assert(last_len == frames * 64 && last_info == info);
                }
            }
            /* a bad length drops the whole packet, not the one after it */
            for (int bad = 0; bad < frames; bad++) {
                const int lengths[] = { 0, BUF_LEN + 1 };
                for (int i = 0; i < 2; i++, cases++) {
                    struct mt76_queue *q = setup(tail, count);
                    descriptors[(tail + bad) % SLOTS].ctrl =
                        NPU_RX_DMA_DESC_DONE_MASK | lengths[i];
                    assert(!poll());
                    check_consumed(q, tail, frames, false);
                    if (frames < SLOTS - 1) {
                        descriptors[q->tail].info &= ~NPU_RX_DMA_PKT_COUNT_MASK;
                        assert(!poll() && delivered == 1 && last_len == 64);
                    }
                }
            }
        }
        for (int mode = 0; mode < 2; mode++, cases++) {
            struct mt76_queue *q = setup(tail, 3);
            if (mode) descriptors[tail].ctrl = 64;
            else q->queued = 0;
            int queued = q->queued;
            assert(poll() == -EBUSY && !barriers && !synced && !delivered);
            assert(q->tail == tail && q->queued == queued && !q->pending);
        }
    }
    printf("NPU RX: %u ownership/wrap/resume/OOM cases passed (MAX_SKB_FRAGS=%d)\n",
           cases, MAX_SKB_FRAGS);
}
'''


def main():
    if len(sys.argv) != 2:
        raise SystemExit(__doc__)
    source = (pathlib.Path(sys.argv[1]) / 'npu.c').read_text()
    start = source.index('static int mt76_npu_rx_process_entry(')
    end = source.index('\n}\n', start) + 3
    with tempfile.TemporaryDirectory(prefix='mt76-npu-rx-') as directory:
        work = pathlib.Path(directory)
        harness = work / 'rx.c'
        harness.write_text(STUBS + source[start:end] + CASES)
        for fragments in (2, 17):
            binary = work / f'rx-{fragments}'
            subprocess.run([
                'cc', '-std=gnu11', '-O1', '-Wall', '-Wextra', '-Werror',
                '-Wno-sign-compare', '-fsanitize=address,undefined',
                f'-DMAX_SKB_FRAGS={fragments}', str(harness), '-o', str(binary)
            ], check=True)
            subprocess.run([str(binary)], check=True)


if __name__ == '__main__':
    main()
