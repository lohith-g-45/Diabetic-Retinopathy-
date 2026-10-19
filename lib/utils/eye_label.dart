/// How an eye side is written for people: "Left (L)" / "Right (R)". The database keeps "L" / "R".
String eyeLabel(String side) {
  switch (side) {
    case 'L':
      return 'Left (L)';
    case 'R':
      return 'Right (R)';
    default:
      return side;
  }
}
