export const initDiagnostics: (logPath: string) => boolean;
export const startCore: () => number;
export const openSession: (onFrame: (frame: Uint8Array) => void) => number;
export const sendFrame: (session: number, frame: Uint8Array) => boolean;
export const sendFrameDiag: (session: number, frame: Uint8Array) => string;
export const closeSession: (session: number) => void;
export const setPlatformHost: (protect: ((fd: number) => Promise<boolean> | boolean) | null) => number;
export const adoptFd: (fd: number) => number;
