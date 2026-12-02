import {useEffect, useRef} from 'react';
import * as THREE from 'three';

const NAVY = 0x102a43, TEAL = 0x2f6f7e, MIST = 0xe8f1f5, DEEP = 0x173f5f, AMBER = 0xf2b880;

/** Mascote 3D minimalista: corpo orgânico + anel âmbar em órbita lenta.
 *  theme="dark" para fundos escuros (login), "light" para fundos claros (dashboard). */
export function Mascot({theme}: {theme: 'dark' | 'light'}) {
 const hostRef = useRef<HTMLDivElement>(null);
 useEffect(() => {
  const host = hostRef.current;
  if (!host) return;
  const reduceMotion = window.matchMedia?.('(prefers-reduced-motion: reduce)').matches ?? false;
  let W = host.clientWidth || 1, H = host.clientHeight || 1;

  const bodyColor = theme === 'dark' ? MIST : DEEP;
  const ringGlow = theme === 'dark' ? 0.55 : 0.3;
  const ambientColor = theme === 'dark' ? 0xbfe3da : MIST;
  const ambientIntensity = theme === 'dark' ? 0.85 : 0.75;

  const scene = new THREE.Scene();
  const camera = new THREE.PerspectiveCamera(32, W / H, 0.1, 50);
  camera.position.set(0, 0.35, 6.4);

  const renderer = new THREE.WebGLRenderer({antialias: true, alpha: true});
  renderer.setPixelRatio(Math.min(window.devicePixelRatio || 1, 2));
  renderer.setSize(W, H);
  host.appendChild(renderer.domElement);

  scene.add(new THREE.AmbientLight(ambientColor, ambientIntensity));
  const key = new THREE.DirectionalLight(0xffffff, theme === 'dark' ? 0.55 : 0.85);
  key.position.set(3, 4, 3); scene.add(key);
  const fill = new THREE.DirectionalLight(TEAL, 0.4);
  fill.position.set(-3, 1, -2); scene.add(fill);
  const rim = new THREE.PointLight(AMBER, theme === 'dark' ? 0.9 : 0.5, 10);
  rim.position.set(0, 1.4, -2); scene.add(rim);

  const rig = new THREE.Group(); scene.add(rig);
  const body = new THREE.Group(); rig.add(body);

  const geo = new THREE.IcosahedronGeometry(1, 4);
  const pos = geo.attributes.position;
  for (let i = 0; i < pos.count; i++) {
   const x = pos.getX(i), y = pos.getY(i), z = pos.getZ(i);
   const n = 1 + 0.035 * Math.sin(x * 3.1 + y * 1.7) + 0.03 * Math.cos(z * 2.3 + y * 2.9);
   pos.setXYZ(i, x * n, y * n, z * n);
  }
  geo.computeVertexNormals();
  geo.scale(1, 0.93, 1.04);

  const mat = new THREE.MeshPhysicalMaterial({
   color: bodyColor, roughness: 0.38, metalness: 0.06,
   clearcoat: 0.55, clearcoatRoughness: 0.3, sheen: 1.0, sheenColor: new THREE.Color(TEAL),
  });
  const core = new THREE.Mesh(geo, mat);
  body.add(core);

  const ringGroup = new THREE.Group();
  ringGroup.rotation.x = 1.05; ringGroup.rotation.z = 0.18;
  rig.add(ringGroup);

  const ringMat = new THREE.MeshStandardMaterial({
   color: AMBER, emissive: AMBER, emissiveIntensity: ringGlow, roughness: 0.4, metalness: 0.25,
  });
  const ringGeo = new THREE.TorusGeometry(1.55, 0.026, 16, 110);
  const ring = new THREE.Mesh(ringGeo, ringMat);
  ringGroup.add(ring);

  const markerMat = new THREE.MeshStandardMaterial({color: AMBER, emissive: AMBER, emissiveIntensity: 0.65});
  const markerGeo = new THREE.SphereGeometry(0.07, 16, 16);
  const marker = new THREE.Mesh(markerGeo, markerMat);
  ringGroup.add(marker);

  const clock = new THREE.Clock();
  let raf = 0;

  function onResize() {
   if (!host) return;
   W = host.clientWidth || 1; H = host.clientHeight || 1;
   camera.aspect = W / H; camera.updateProjectionMatrix();
   renderer.setSize(W, H);
  }
  window.addEventListener('resize', onResize);

  function animate() {
   raf = requestAnimationFrame(animate);
   const dt = Math.min(clock.getDelta(), 0.05), t = clock.elapsedTime;
   if (!reduceMotion) {
    body.position.y = Math.sin(t * 0.9) * 0.075;
    body.rotation.y = Math.sin(t * 0.35) * 0.2;
    ringGroup.rotation.y += dt * 0.26;
    const ma = t * 0.26;
    marker.position.set(Math.cos(ma) * 1.55, Math.sin(ma) * 1.55, 0);
   }
   renderer.render(scene, camera);
  }
  animate();

  return () => {
   cancelAnimationFrame(raf);
   window.removeEventListener('resize', onResize);
   renderer.dispose();
   geo.dispose(); mat.dispose();
   ringGeo.dispose(); ringMat.dispose();
   markerGeo.dispose(); markerMat.dispose();
   host.removeChild(renderer.domElement);
  };
 }, [theme]);

 return <div ref={hostRef} style={{width: '100%', height: '100%'}} aria-hidden="true"/>;
}
