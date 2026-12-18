export const redirectLog: (path: string) => void;
export const startTunnel: (provider: string, localUrl: string, arg1: string, arg2: string, logFile: string) => void;
export const stopTunnel: () => void;
export const getStatus: () => string;
