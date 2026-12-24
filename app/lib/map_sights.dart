/// The little drawings on the map seen from far out: a landmark beside its city, and company for the oceans.
/// The drawings themselves are in tool/make_map_art.py. The first ones win when two don't fit.
const mapLandmarks = <(String, double, double)>[
  // India and its neighbours
  ('taj', 27.18, 78.02),
  ('gateway', 19.07, 72.88),
  ('soudha', 12.97, 77.59),
  ('charminar', 17.39, 78.48),
  ('india-gate', 28.61, 77.21),
  ('palm', 15.40, 73.95), // Goa
  ('gopuram', 9.93, 78.12), // Madurai
  ('jaipur', 26.91, 75.79),
  ('bridge', 22.57, 88.36), // Kolkata
  ('golden-temple', 31.63, 74.87),
  ('houseboat', 9.93, 76.27), // Kochi
  ('stupa', 27.71, 85.32), // Kathmandu
  // Asia
  ('fuji', 35.36, 138.73),
  ('torii', 35.01, 135.77), // Kyoto
  ('great-wall', 40.43, 116.57),
  ('pagoda', 37.57, 126.98), // Seoul
  ('pagoda', 21.03, 105.85), // Hanoi
  ('wat', 13.75, 100.50), // Bangkok
  ('petronas', 3.14, 101.69),
  ('marina', 1.29, 103.85),
  ('bali', -8.65, 115.22),
  ('burj', 25.20, 55.27),
  ('palm', 4.18, 73.51), // Malé
  ('palm', 7.88, 98.39), // Phuket
  ('stupa', 7.96, 80.76), // Sri Lanka
  ('sophia', 41.01, 28.98),
  // Europe
  ('eiffel', 48.86, 2.35),
  ('clock', 51.51, -0.13),
  ('colosseum', 41.90, 12.50),
  ('sagrada', 41.39, 2.17),
  ('parthenon', 37.98, 23.73),
  ('brandenburg', 52.52, 13.40),
  ('windmill', 52.37, 4.90),
  ('basil', 55.75, 37.62),
  // Africa
  ('pyramids', 30.04, 31.24),
  ('minaret', 31.63, -7.98), // Marrakech
  ('acacia', -1.29, 36.82), // Nairobi
  ('acacia', -2.33, 34.83), // Serengeti
  ('table-mountain', -33.92, 18.42),
  // The Americas
  ('skyscraper', 40.71, -74.01),
  ('golden-gate', 37.77, -122.42),
  ('tower', 43.65, -79.38), // Toronto
  ('palm', 25.76, -80.19), // Miami
  ('palm', 21.31, -157.86), // Honolulu
  ('step-pyramid', 20.68, -88.57), // Chichén Itzá
  ('rio', -22.91, -43.17),
  ('obelisk', -34.60, -58.38), // Buenos Aires
  // Oceania
  ('opera', -33.87, 151.21),
  ('tower', -36.85, 174.76), // Auckland
];

/// Whales, boats and compasses, well away from land and from the names of the seas.
const mapAtSea = <(String, double, double)>[
  ('whale', 14.6, 66.8),
  ('sail', 11.2, 86.4),
  ('compass', 1.5, 66.5),
  ('sail', 20.2, 64.2),
  ('whale', -6.5, 88.5),
  ('sail', -22, 72),
  ('compass', -33, 88),
  ('whale', -41, 62),
  ('sail', 36.2, 17.8),
  ('whale', 45.5, -17),
  ('compass', 38, -36),
  ('sail', 27, -46),
  ('whale', 8, -36),
  ('sail', -10, -19),
  ('compass', -28, -18),
  ('whale', -40, -34),
  ('whale', 66, -2),
  ('sail', 57, -33),
  ('whale', 33, -140),
  ('compass', 18, -135),
  ('sail', 2, -118),
  ('whale', -18, -105),
  ('sail', -36, -98),
  ('compass', -46, -135),
  ('whale', 45, 164),
  ('sail', 28, 152),
  ('compass', 14, 160),
  ('whale', 17.5, 131),
  ('sail', -2, 172),
  ('whale', -44, 128),
  ('sail', -39, 163),
  ('sail', 13.5, 113.8),
  ('whale', -15, 106),
];
