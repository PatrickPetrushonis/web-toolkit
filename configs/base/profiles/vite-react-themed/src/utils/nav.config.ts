import type { NavItem } from '../components/Nav';

// Header menu entries the site owns: the toolkit copies this file once and never overwrites it.
// An empty list means no menu: Nav renders nothing.
//
// Each entry is a button with a kind, a label and an href, and may set primary to give it the
// primary look of the nav styles:
//   { kind: 'anchor', label: 'Story', href: '#story' }       an element of the home page
//   { kind: 'page', label: 'Contact', href: '/contact' }     a route of the site
//   { kind: 'external', label: 'Eidetus', href: 'https://www.eidetus.com' }   another site
export const HEADER_NAV: readonly NavItem[] = [];
