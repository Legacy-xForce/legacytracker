import { onBeforeUnmount, watch, type Ref } from 'vue';

/**
 * Closes a popover when the pointer goes elsewhere or Escape/Tab is pressed,
 * focusing `trigger` again on Escape. Listeners only exist while it is open.
 */
export function useDismissable(root: Ref<HTMLElement | null>, open: Ref<boolean>, trigger?: () => HTMLElement | null) {
    function onPointerDown(event: PointerEvent) {
        if (root.value && !root.value.contains(event.target as Node)) open.value = false;
    }

    function onKey(event: KeyboardEvent) {
        if (!open.value) return;
        if (event.key === 'Escape') {
            open.value = false;
            trigger?.()?.focus();
        } else if (event.key === 'Tab') {
            open.value = false;
        }
    }

    watch(open, (isOpen) => {
        if (isOpen) {
            document.addEventListener('pointerdown', onPointerDown, true);
            document.addEventListener('keydown', onKey);
        } else {
            document.removeEventListener('pointerdown', onPointerDown, true);
            document.removeEventListener('keydown', onKey);
        }
    });

    onBeforeUnmount(() => {
        document.removeEventListener('pointerdown', onPointerDown, true);
        document.removeEventListener('keydown', onKey);
    });
}
