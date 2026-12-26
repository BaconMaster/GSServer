using System;
using GS.Principles;
using GS.Server.SkyTelescope;
using Microsoft.VisualStudio.TestTools.UnitTesting;

namespace AlignmentModelTests
{
    [TestClass]
    public class LimitForecastTests
    {
        private const double Sidereal = 15.041067;

        /// <summary>North, declination 20, stops 10 degrees past the meridian</summary>
        private static LimitForecastInput EastLooking(double hourAngleDegrees)
        {
            return new LimitForecastInput
            {
                AxisX = 180 + hourAngleDegrees, AxisY = 160, Latitude = 40, TrackingRate = Sidereal,
                HourAngleLimit = 5, AxisTrackingLimit = 5, MeridianStop = true
            };
        }

        private static LimitForecastInput WestLooking(double hourAngleDegrees)
        {
            var input = EastLooking(0);
            input.AxisX = hourAngleDegrees;
            input.AxisY = 20;
            return input;
        }

        [TestMethod]
        public void EastLooking_CountsToTheMeridianLimit()
        {
            var forecast = LimitForecast.Create(EastLooking(-30));
            Assert.AreEqual(LimitOutcome.StopTracking, forecast.Outcome);
            Assert.IsFalse(forecast.IsHorizon);
            Assert.AreEqual(40 / Sidereal, forecast.TimeLeft.TotalHours, 1e-6);
            Assert.AreEqual(30 / Sidereal, forecast.TimeToMeridian.Value.TotalHours, 1e-6);
        }

        [TestMethod]
        public void PastTheMeridian_KeepsCountingWithoutAMeridianTime()
        {
            var forecast = LimitForecast.Create(EastLooking(4));
            Assert.AreEqual(6 / Sidereal, forecast.TimeLeft.TotalHours, 1e-6);
            Assert.IsNull(forecast.TimeToMeridian);
        }

        [TestMethod]
        public void PastTheLimit_IsZero()
        {
            Assert.AreEqual(TimeSpan.Zero, LimitForecast.Create(EastLooking(11)).TimeLeft);
        }

        [TestMethod]
        public void NoAction_WarnsAtTheFlipAngleWithoutTheTrackingLimit()
        {
            var input = EastLooking(-30);
            input.MeridianStop = false;
            var forecast = LimitForecast.Create(input);
            Assert.AreEqual(LimitOutcome.Warn, forecast.Outcome);
            Assert.AreEqual(35 / Sidereal, forecast.TimeLeft.TotalHours, 1e-6);
        }

        [TestMethod]
        public void Park_WinsOverStop()
        {
            var input = EastLooking(-30);
            input.MeridianPark = true;
            Assert.AreEqual(LimitOutcome.Park, LimitForecast.Create(input).Outcome);
        }

        [TestMethod]
        public void EastLooking_IgnoresTheHorizonLimitLikeTheServerDoes()
        {
            var input = EastLooking(-30);
            input.HorizonStop = true;
            input.HorizonLimit = 85;
            Assert.IsFalse(LimitForecast.Create(input).IsHorizon);
        }

        [TestMethod]
        public void WestLooking_ReachesTheHorizonLimitAtThatAltitude()
        {
            var input = WestLooking(20);
            input.HorizonPark = true;
            input.HorizonLimit = 15;
            var forecast = LimitForecast.Create(input);
            Assert.AreEqual(LimitOutcome.Park, forecast.Outcome);
            Assert.IsTrue(forecast.IsHorizon);
            Assert.IsNull(forecast.TimeToMeridian);
            var hourAngle = (20 + forecast.TimeLeft.TotalHours * Sidereal) / 15;
            Assert.AreEqual(15, Coordinate.HaDec2AltAz(hourAngle, 20, 40)[0], 1e-4);
        }

        [TestMethod]
        public void WestLooking_WithoutAHorizonLimitSaysWhenTheTargetSets()
        {
            var forecast = LimitForecast.Create(WestLooking(20));
            Assert.AreEqual(LimitOutcome.Sets, forecast.Outcome);
            var hourAngle = (20 + forecast.TimeLeft.TotalHours * Sidereal) / 15;
            Assert.AreEqual(0, Coordinate.HaDec2AltAz(hourAngle, 20, 40)[0], 1e-4);
        }

        [TestMethod]
        public void WestLooking_CircumpolarTargetHasNoLimitWithin12Hours()
        {
            var input = WestLooking(1);
            input.AxisY = 80;
            Assert.AreEqual(LimitOutcome.None, LimitForecast.Create(input).Outcome);
        }

        [TestMethod]
        public void South_MirrorsBothSides()
        {
            // Looking east in the south the declination axis is not through the pole
            var east = EastLooking(0);
            east.Latitude = -40;
            east.AxisX = -30;
            east.AxisY = 20;
            var forecast = LimitForecast.Create(east);
            Assert.AreEqual(40 / Sidereal, forecast.TimeLeft.TotalHours, 1e-6);
            Assert.AreEqual(30 / Sidereal, forecast.TimeToMeridian.Value.TotalHours, 1e-6);

            var west = east;
            west.AxisX = 20 - 180;
            west.AxisY = 160;
            west.HorizonStop = true;
            west.HorizonLimit = 15;
            forecast = LimitForecast.Create(west);
            Assert.IsTrue(forecast.IsHorizon);
            var hourAngle = (20 + forecast.TimeLeft.TotalHours * Sidereal) / 15;
            Assert.AreEqual(15, Coordinate.HaDec2AltAz(hourAngle, -20, -40)[0], 1e-4);
        }

        [TestMethod]
        public void UnknownPosition_HasNoForecast()
        {
            var input = EastLooking(-30);
            input.AxisX = double.NaN;
            Assert.AreEqual(LimitOutcome.None, LimitForecast.Create(input).Outcome);
        }
    }
}
