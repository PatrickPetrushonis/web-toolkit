import { useEffect, useRef, useState } from 'react';

// The box of an element a height measures: 'border' is the whole rendered height, with the padding
// and the border (offsetHeight); 'content' leaves them out.
export type ElementBox = 'border' | 'content';

// The rendered height of the element the returned ref is attached to,
// updated whenever the element resizes.
export function useElementHeight<T extends HTMLElement>(box: ElementBox = 'border') {
  const ref = useRef<T>(null);
  const [height, setHeight] = useState(0);

  useEffect(() => {
    const element = ref.current;
    if (!element) return;
    const measure = () => {
      if (box === 'border') return element.offsetHeight;
      const style = getComputedStyle(element);
      return element.clientHeight - parseFloat(style.paddingTop) - parseFloat(style.paddingBottom);
    };
    const update = () => setHeight(measure());
    update();
    const observer = new ResizeObserver(update);
    observer.observe(element);
    return () => observer.disconnect();
  }, [box]);

  return [ref, height] as const;
}
