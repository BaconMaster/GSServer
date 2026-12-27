using System;
using System.Threading;
using GS.Principles;
using GS.Server.SkyTelescope;
using Microsoft.VisualStudio.TestTools.UnitTesting;

namespace AlignmentModelTests
{
    [TestClass]
    public class LimitTestTests
    {
        /// <summary>Tracks a little further on every look and has its own limit</summary>
        private sealed class FakeMount : ILimitTestMount
        {
            public double StopsAtX = double.MaxValue;
            public double StopsAtAltitude = double.MinValue;
            public double UserStopsAtX = double.MaxValue;
            public bool Parks;
            public bool SlewFails;
            private double _x = 90, _y = 90;
            private int _parkLooks;

            public double AxisX => _x;
            public double Altitude => Coordinate.HaDec2AltAz(_x / 15, _y, 40)[0];
            public bool Parking { get; private set; }
            public bool Parked => Parking && ++_parkLooks > 3;
            public bool LimitAlarm { get; private set; }
            private bool _tracking;
            public bool Tracking
            {
                get
                {
                    if (!_tracking) { return false; }
                    _x += 0.01;
                    LimitAlarm = _x >= StopsAtX || Altitude <= StopsAtAltitude;
                    if (_x >= UserStopsAtX) { _tracking = false; }
                    if (LimitAlarm && !WarnOnly)
                    {
                        _tracking = false;
                        if (Parks) { Parking = true; _x = 90; }
                    }
                    return _tracking;
                }
                set => _tracking = value;
            }
            public bool WarnOnly;

            public void Slew(double axisX, double axisY)
            {
                if (SlewFails) { return; }
                _x = axisX;
                _y = axisY;
            }
        }

        private static LimitTestOutcome Run(FakeMount mount, LimitTestPlan plan, out double position, bool warnOnly = false)
        {
            var outcome = LimitTest.Run(mount, plan, warnOnly, CancellationToken.None, out position, 1);
            Assert.IsFalse(mount.Tracking, "The test left the mount tracking");
            return outcome;
        }

        [TestMethod]
        public void StopAtTheMeridianLimit_Passes()
        {
            Assert.AreEqual(LimitTestOutcome.Stopped, Run(new FakeMount { StopsAtX = 200 }, LimitTestPlan.Meridian(20), out var position));
            Assert.AreEqual(20, position, 0.05);
        }

        [TestMethod]
        public void ParkAtTheMeridianLimit_Passes()
        {
            var mount = new FakeMount { StopsAtX = 200, Parks = true };
            Assert.AreEqual(LimitTestOutcome.Parked, Run(mount, LimitTestPlan.Meridian(20), out var position));
            Assert.AreEqual(20, position, 0.05);
        }

        [TestMethod]
        public void StopAtTheHorizonLimit_Passes()
        {
            var plan = LimitTestPlan.Horizon(15, 40).Value;
            Assert.AreEqual(LimitTestOutcome.Stopped, Run(new FakeMount { StopsAtAltitude = 15 }, plan, out var position));
            Assert.AreEqual(15, position, 0.05);
        }

        [TestMethod]
        public void NothingStopsIt_IsMissed()
        {
            Assert.AreEqual(LimitTestOutcome.Missed, Run(new FakeMount(), LimitTestPlan.Meridian(20), out _));
            Assert.AreEqual(LimitTestOutcome.Missed, Run(new FakeMount(), LimitTestPlan.Horizon(15, 40).Value, out _));
        }

        [TestMethod]
        public void StopsTooLate_IsMissed()
        {
            Assert.AreEqual(LimitTestOutcome.Missed, Run(new FakeMount { StopsAtX = 201 }, LimitTestPlan.Meridian(20), out _));
        }

        [TestMethod]
        public void WarningOnly_NeedsTheWarning()
        {
            Assert.AreEqual(LimitTestOutcome.WarnedOnly,
                Run(new FakeMount { StopsAtX = 195, WarnOnly = true }, LimitTestPlan.Meridian(15), out _, true));
            Assert.AreEqual(LimitTestOutcome.Missed, Run(new FakeMount(), LimitTestPlan.Meridian(15), out _, true));
        }

        [TestMethod]
        public void SomeoneStopsItBeforeTheLimit_IsNotAPass()
        {
            var mount = new FakeMount { StopsAtX = 200, UserStopsAtX = 199.9 };
            Assert.AreEqual(LimitTestOutcome.Interrupted, Run(mount, LimitTestPlan.Meridian(20), out _));
        }

        [TestMethod]
        public void SlewThatDidNotArrive_IsNotAPass()
        {
            Assert.AreEqual(LimitTestOutcome.Interrupted, Run(new FakeMount { SlewFails = true }, LimitTestPlan.Meridian(20), out _));
        }

        [TestMethod]
        public void Cancelled_StopsTracking()
        {
            var mount = new FakeMount();
            var source = new CancellationTokenSource(30);
            Assert.AreEqual(LimitTestOutcome.Interrupted, LimitTest.Run(mount, LimitTestPlan.Meridian(20), false, source.Token, out _, 20));
            Assert.IsFalse(mount.Tracking);
        }

        [TestMethod]
        public void HorizonPlan_StartsJustAboveTheLimitInTheWest()
        {
            var plan = LimitTestPlan.Horizon(-20, 40).Value;
            Assert.AreEqual(-19.85, Coordinate.HaDec2AltAz(plan.StartX / 15, plan.StartY, 40)[0], 1e-3);
            Assert.IsTrue(plan.StartX > 0 && plan.StartX < 180);
            Assert.IsNull(LimitTestPlan.Horizon(20, 75), "The equator never gets to 20 degrees there");
        }
    }
}
