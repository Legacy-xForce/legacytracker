import { onBeforeUnmount, onMounted, ref, watch, type Ref } from 'vue';

/** The current time, refreshed on an interval, for labels like "here for 12m". */
export function useNow(intervalMs = 5_000, active?: Ref<boolean>) {
    const now = ref(Date.now());
    let timer: ReturnType<typeof setInterval> | undefined;

    const stop = () => {
        clearInterval(timer);
        timer = undefined;
    };
    const start = () => {
        stop();
        now.value = Date.now();
        timer = setInterval(() => (now.value = Date.now()), intervalMs);
    };

    onMounted(() => {
        if (!active || active.value) start();
    });
    if (active) watch(active, (isActive) => (isActive ? start() : stop()));
    onBeforeUnmount(stop);
    return now;
}
