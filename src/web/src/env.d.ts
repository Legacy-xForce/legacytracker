/// <reference types="vite/client" />

interface ImportMetaEnv {
    readonly VITE_BACKEND_URL?: string;
    readonly VITE_AUTH_URL?: string;
    readonly VITE_OIDC_CLIENT_ID?: string;
    readonly VITE_CALENDAR_URL?: string;
    readonly VITE_CALENDAR_WEB_URL?: string;
    readonly VITE_MAPBOX_TOKEN?: string;
}

declare module 'vue3-emoji-picker' {
    import { DefineComponent } from 'vue';
    const component: DefineComponent<object, object, any>;
    export default component;
}

declare module 'vue3-emoji-picker/css' {
    const content: any;
    export default content;
}

declare const __COMMIT_HASH__: string;
