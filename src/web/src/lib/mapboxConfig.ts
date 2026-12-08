import { config } from '../config';

/** Fails early with an actionable message when a local build lost its token. */
export function assertMapboxConfigured(): void {
    if (!config.mapboxToken) {
        throw new Error(
            'VITE_MAPBOX_TOKEN is missing. Set the Mapbox public token in .env.local or the build environment (see docs/mapbox.md).'
        );
    }
}
