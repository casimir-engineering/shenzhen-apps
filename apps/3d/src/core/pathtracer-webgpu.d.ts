declare module "three-gpu-pathtracer/webgpu" {
  import type { Camera, Scene } from "three";
  import type { WebGPURenderer } from "three/webgpu";
  export class WebGPUPathTracer {
    constructor(renderer: WebGPURenderer);
    pause: boolean;
    maxSamples: number;
    maxBounces: number;
    maxTransparentBounces: number;
    frameBudget: number;
    dynamicLowRes: boolean;
    minSamples: number;
    fadeDuration: number;
    renderDelay: number;
    synchronizeRenderSize: boolean;
    setScene(scene: Scene, camera: Camera): void;
    /** The camera given to setScene()/setCamera(). */
    readonly camera: Camera | undefined;
    /** Rebuilds the material kernel (a new pipeline compile); updateCamera() only re-reads the matrices. */
    setCamera(camera: Camera): void;
    updateCamera(): void;
    setSize(width: number, height: number): void;
    reset(): void;
    renderSample(): void;
    getSampleCountsAsync(): Promise<{
      min: number;
      max: number;
      avg: number;
      samplesPerSecond: number;
    }>;
    dispose(): void;
  }
}
