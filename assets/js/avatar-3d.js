import * as THREE from "three";
import { GLTFLoader } from "three/addons/loaders/GLTFLoader.js";
import { OrbitControls } from "three/addons/controls/OrbitControls.js";
import { DRACOLoader } from "three/addons/loaders/DRACOLoader.js";
import { KTX2Loader } from "three/addons/loaders/KTX2Loader.js";
import { MeshoptDecoder } from "three/addons/libs/meshopt_decoder.module.js";

/*
 * Lazy-loaded avatar viewer.
 * Each character is ONE rigged GLB containing:
 *   - the base body and skeleton
 *   - outfit_bronze, outfit_silver, outfit_gold, outfit_elite groups
 *   - optional idle animation
 * Outfit groups are skinned to the same skeleton and are toggled, not re-downloaded.
 */
const TIERS = ["base", "bronze", "silver", "gold", "elite"];
const CHARACTER_FILES = {
  explorer: "explorer/character.glb",
  scientist: "scientist/character.glb",
  guardian: "guardian/character.glb",
  enchanter: "enchanter/character.glb"
};

export class Avatar3DViewer {
  constructor(container, { assetBase = "/assets/avatars/" } = {}) {
    this.container = container;
    this.assetBase = assetBase.endsWith("/") ? assetBase : assetBase + "/";
    this.renderer = null;
    this.scene = null;
    this.camera = null;
    this.controls = null;
    this.loader = null;
    this.currentRoot = null;
    this.currentCharacter = null;
    this.cache = new Map();
    this.frame = 0;
    this.resizeObserver = null;
    this.destroyed = false;
    this.status = container.querySelector("[data-avatar-status]");
    this.canvasHost = container.querySelector("[data-avatar-canvas]");
    this.initRenderer();
  }

  initRenderer() {
    if (!this.canvasHost || !("WebGLRenderingContext" in window)) {
      this.setStatus("3D preview is not supported in this browser. Your selected outfit can still be equipped below.");
      return;
    }
    try {
      this.renderer = new THREE.WebGLRenderer({ antialias: false, alpha: true, powerPreference: "low-power" });
      this.renderer.setPixelRatio(Math.min(window.devicePixelRatio || 1, 1.5));
      this.renderer.setSize(this.canvasHost.clientWidth || 640, this.canvasHost.clientHeight || 420);
      this.renderer.outputColorSpace = THREE.SRGBColorSpace;
      this.renderer.toneMapping = THREE.ACESFilmicToneMapping;
      this.renderer.toneMappingExposure = 1.05;
      this.canvasHost.appendChild(this.renderer.domElement);

      this.scene = new THREE.Scene();
      this.scene.background = null;
      this.camera = new THREE.PerspectiveCamera(32, 1, 0.1, 100);
      this.camera.position.set(0, 1.35, 4.8);

      this.scene.add(new THREE.HemisphereLight(0xffffff, 0x718099, 2.0));
      const key = new THREE.DirectionalLight(0xffffff, 3.0);
      key.position.set(3, 5, 4);
      this.scene.add(key);
      const fill = new THREE.DirectionalLight(0xd9e6ff, 1.2);
      fill.position.set(-4, 2, -3);
      this.scene.add(fill);

      this.controls = new OrbitControls(this.camera, this.renderer.domElement);
      this.controls.enableDamping = true;
      this.controls.dampingFactor = 0.07;
      this.controls.enablePan = false;
      this.controls.minDistance = 2.4;
      this.controls.maxDistance = 7;
      this.controls.target.set(0, 1.05, 0);
      this.controls.maxPolarAngle = Math.PI * 0.88;

      const draco = new DRACOLoader();
      draco.setDecoderPath("https://www.gstatic.com/draco/versioned/decoders/1.5.7/");
      const ktx2 = new KTX2Loader();
      ktx2.setTranscoderPath("https://cdn.jsdelivr.net/npm/three@0.180.0/examples/jsm/libs/basis/");
      ktx2.detectSupport(this.renderer);
      this.loader = new GLTFLoader();
      this.loader.setDRACOLoader(draco);
      this.loader.setKTX2Loader(ktx2);
      this.loader.setMeshoptDecoder(MeshoptDecoder);

      this.resizeObserver = new ResizeObserver(() => this.resize());
      this.resizeObserver.observe(this.canvasHost);
      this.resize();
      this.animate();
    } catch (error) {
      console.error("Avatar viewer initialisation failed:", error);
      this.setStatus("The 3D viewer could not start on this device. You can still equip outfits below.");
    }
  }

  setStatus(message) {
    if (this.status) this.status.textContent = message;
  }

  resize() {
    if (!this.renderer || !this.camera) return;
    const width = Math.max(1, this.canvasHost.clientWidth);
    const height = Math.max(1, this.canvasHost.clientHeight);
    this.camera.aspect = width / height;
    this.camera.updateProjectionMatrix();
    this.renderer.setSize(width, height, false);
  }

  async showCharacter(slug, tier = "base") {
    if (!this.renderer || this.destroyed) return;
    if (!CHARACTER_FILES[slug]) {
      this.setStatus("Choose a character to preview.");
      return;
    }
    this.setStatus("Loading 3D character…");
    try {
      let record = this.cache.get(slug);
      if (!record) {
        const url = new URL(CHARACTER_FILES[slug], this.assetBase).toString();
        const gltf = await this.loader.loadAsync(url);
        record = { scene: gltf.scene, animations: gltf.animations || [] };
        this.cache.set(slug, record);
      }
      if (this.destroyed) return;
      if (this.currentRoot) this.scene.remove(this.currentRoot);
      this.currentRoot = record.scene;
      this.currentCharacter = slug;
      this.currentRoot.position.set(0, 0, 0);
      this.currentRoot.rotation.set(0, 0, 0);
      this.currentRoot.scale.setScalar(1);
      this.scene.add(this.currentRoot);
      this.applyTier(tier);
      this.fitCamera(this.currentRoot);
      this.setStatus("Drag to rotate · Scroll or pinch to zoom");
      this.currentRoot.traverse(object => {
        if (object.isMesh) {
          object.castShadow = false;
          object.receiveShadow = false;
          if (object.material) object.material.needsUpdate = true;
        }
      });
      if (record.animations.length) {
        this.mixer = new THREE.AnimationMixer(this.currentRoot);
        const idle = record.animations.find(a => /idle/i.test(a.name)) || record.animations[0];
        this.mixer.clipAction(idle).play();
      } else {
        this.mixer = null;
      }
    } catch (error) {
      console.warn("Could not load avatar model:", slug, error);
      this.setStatus("The " + slug + " 3D model has not been installed yet. Outfit selection and achievements are still available.");
    }
  }

  applyTier(tier = "base") {
    if (!this.currentRoot) return;
    const selected = TIERS.includes(tier) ? tier : "base";
    this.currentRoot.traverse(object => {
      if (!object.isGroup) return;
      const match = object.name.match(/^outfit_(base|bronze|silver|gold|elite)$/i);
      if (match) object.visible = match[1].toLowerCase() === selected;
    });
    this.setStatus("Showing " + selected + " outfit · Drag to rotate");
  }

  fitCamera(root) {
    const bounds = new THREE.Box3().setFromObject(root);
    const size = bounds.getSize(new THREE.Vector3());
    const center = bounds.getCenter(new THREE.Vector3());
    const height = Math.max(size.y, 1.4);
    this.controls.target.copy(center);
    this.camera.position.set(center.x, center.y + height * 0.12, center.z + height * 2.7);
    this.controls.minDistance = height * 1.15;
    this.controls.maxDistance = height * 4.2;
    this.controls.update();
  }

  animate() {
    if (this.destroyed || !this.renderer) return;
    this.frame = requestAnimationFrame(() => this.animate());
    const delta = this.clock ? this.clock.getDelta() : 0;
    if (!this.clock) this.clock = new THREE.Clock();
    if (this.mixer) this.mixer.update(Math.min(delta, 0.05));
    this.controls?.update();
    this.renderer.render(this.scene, this.camera);
  }

  destroy() {
    this.destroyed = true;
    cancelAnimationFrame(this.frame);
    this.resizeObserver?.disconnect();
    this.controls?.dispose();
    this.cache.forEach(record => {
      record.scene.traverse(object => {
        if (object.geometry) object.geometry.dispose();
        if (object.material) {
          const materials = Array.isArray(object.material) ? object.material : [object.material];
          materials.forEach(material => {
            Object.values(material).forEach(value => {
              if (value && value.isTexture) value.dispose();
            });
            material.dispose();
          });
        }
      });
    });
    this.cache.clear();
    this.renderer?.dispose();
    this.renderer?.domElement.remove();
  }
}
