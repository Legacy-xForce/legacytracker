<script setup lang="ts">
import { formatShortDate, formatUpdatedAgo } from '../../lib/format';
import type { ApiToken } from '../../api/apiTokens';

defineProps<{ token: ApiToken; owner?: string | null }>();

function usage(token: ApiToken): string {
    const created = `Created ${formatShortDate(token.createdAt)}`;
    if (token.lastUsedAt === null) return `${created} · Never used`;
    return `${created} · Used ${formatUpdatedAgo(Date.now() - token.lastUsedAt)}`;
}
</script>

<template>
    <div class="flex min-w-0 flex-1 items-center gap-3">
        <div class="min-w-0 flex-1">
            <p class="flex flex-wrap items-center gap-2">
                <span class="type-title-sm truncate">{{ token.name }}</span>
                <span
                    class="type-label-sm shrink-0 rounded-sm px-1.5 py-0.5 uppercase"
                    :class="
                        token.scope === 'write'
                            ? 'bg-error-container text-on-error-container'
                            : 'bg-secondary-container text-on-secondary-container'
                    "
                    >{{ token.scope }}</span
                >
            </p>
            <p class="type-body-sm text-on-surface-variant mt-0.5 truncate font-mono">{{ token.hint }}</p>
            <p class="type-body-sm text-on-surface-variant mt-0.5">{{ usage(token) }}</p>
            <p
                v-if="token.allowedIps.length"
                class="type-body-sm text-on-surface-variant mt-0.5 truncate font-mono"
                :title="token.allowedIps.join(', ')"
                data-allowed-ips
            >
                From {{ token.allowedIps.join(', ') }}
            </p>
            <p v-if="owner" class="type-body-sm text-on-surface-variant mt-0.5 truncate">Owner: {{ owner }}</p>
        </div>
        <slot name="action" />
    </div>
</template>
